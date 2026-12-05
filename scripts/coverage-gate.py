#!/usr/bin/env python3
"""CI 覆盖率闸门：总行覆盖棘轮 + Services/Sync 新增行 diff 覆盖。

口径（完整说明见 docs/coverage-gate.md）：

1. 总行覆盖率 = xccov 报告里「产品 target」的 coveredLines / executableLines 之和。
   测试 bundle（*.xctest）不计入——测试代码写多写少不该改变产品覆盖率。
   低于 scripts/coverage-baseline.json 的 totalLineCoverage（只降不升）→ 退出 1。
2. diff 覆盖率 = git diff -U0 <base>...HEAD 限定 TingFi/Services/** 与 TingFi/Sync/**，
   「新增且可执行」的行中，执行次数 > 0 的占比；低于 diffThreshold（默认 60%）→ 退出 1。
   非可执行新增行（空行 / 注释 / 纯声明）不在覆盖率数据里，不计入分母。
3. base 不可用（未提供 / 全 0 / 浅克隆缺对象）→ 明确打印 SKIP diff，diff 不判，
   总覆盖照查——不静默通过，也不误红。
4. 任何输入缺失 / 损坏 / 无法解析 → 退出 1（fail-closed），绝不默认绿。

逐行执行次数来源（按优先级）：
- 报告 JSON 的 file 条目自带 lines（合成数据 / 未来格式）；
- 否则用 xcrun xccov view --archive --file <path> --json <xcresult> 现取（CI 的真实路径）。
  只给了 --report 而没给 --xcresult、且报告无逐行数据时，diff 覆盖率无法测量 → 退出 1，
  不会假装通过（总覆盖率仍然照查）。

用法：
  python3 scripts/coverage-gate.py --report report.json --base <sha> --xcresult Tests.xcresult
  python3 scripts/coverage-gate.py --report report.json --print-current   # 只测量/打印，不判定
  python3 scripts/coverage-gate.py --selftest

注意：--print-current 仅供校准/本地查看，CI 必须不带它（否则等于关掉闸门）。

退出码：0 通过（含 diff SKIP）；1 门禁失败或输入无效；2 用法错误。
"""

from __future__ import annotations

import argparse
import contextlib
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

DEFAULT_BASELINE = Path(__file__).resolve().parent / "coverage-baseline.json"
DEFAULT_PRODUCT_TARGET = "TingFi.app"
DIFF_PATHS = ("TingFi/Services", "TingFi/Sync")
EPS = 1e-9
HUNK_RE = re.compile(r"^@@ -[0-9]+(?:,[0-9]+)? [+]([0-9]+)(?:,([0-9]+))? @@")
SHA_RE = re.compile(r"^[0-9a-fA-F]{4,40}$")


class GateError(Exception):
    """输入 / 测量问题：一律 fail-closed。"""


# ---------------------------------------------------------------- 输入


def load_json(path: Path) -> dict:
    if not path.is_file():
        raise GateError(f"文件不存在：{path}")
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        raise GateError(f"无法解析 JSON（{path}）：{exc}") from exc
    if not isinstance(data, dict):
        raise GateError(f"JSON 顶层必须是对象（{path}）")
    return data


def load_baseline(path: Path) -> tuple[float, float, float]:
    data = load_json(path)
    try:
        total = float(data["totalLineCoverage"])
        diff = float(data["diffThreshold"])
        tolerance = float(data.get("tolerancePoints", 0.0))
    except (KeyError, TypeError, ValueError) as exc:
        raise GateError(
            f"基线缺少/非法字段 totalLineCoverage 或 diffThreshold（{path}）：{exc}"
        ) from exc
    if not 0.0 <= total <= 100.0 or not 0.0 <= diff <= 100.0 or not 0.0 <= tolerance <= 5.0:
        raise GateError(f"基线取值越界（total/diff 0–100，tolerance 0–5）：{path} → {total} / {diff} / {tolerance}")
    return total, diff, tolerance


# ---------------------------------------------------------------- 总覆盖


def _as_int(value) -> int | None:
    if isinstance(value, bool):
        return None
    try:
        return int(value)
    except (TypeError, ValueError):
        return None


def _is_test_target(name: str) -> bool:
    return name.endswith(".xctest") or name.endswith("Tests") or name.endswith("Test")


def _counts(obj: dict) -> tuple[int, int] | None:
    """返回 (covered, executable)。缺 executableLines 时用 lineCoverage 反推。"""
    covered = _as_int(obj.get("coveredLines"))
    executable = _as_int(obj.get("executableLines"))
    if covered is not None and executable is not None and executable >= 0 and covered <= executable:
        return covered, executable
    if covered is not None:
        ratio = obj.get("lineCoverage")
        if isinstance(ratio, (int, float)) and ratio > 0:
            return covered, max(covered, int(round(covered / float(ratio))))
    return None


def _files_counts(target: dict) -> tuple[int, int] | None:
    covered = executable = 0
    found = False
    for entry in target.get("files") or []:
        if not isinstance(entry, dict):
            continue
        pair = _counts(entry)
        if pair is None:
            continue
        covered += pair[0]
        executable += pair[1]
        found = True
    return (covered, executable) if found else None


def _is_product_target(target: dict, product_target: str) -> bool:
    """只认产品 App target；SPM PackageProduct / appex / xctest 一律排除。"""
    name = str(target.get("name", ""))
    if name == product_target:
        return True
    path = str(target.get("buildProductPath", ""))
    return path.endswith("/" + product_target + "/" + product_target.rsplit(".", 1)[0])


def total_coverage(report: dict, product_target: str = DEFAULT_PRODUCT_TARGET
                   ) -> tuple[int, int, list[str], str]:
    targets = [t for t in report.get("targets") or [] if isinstance(t, dict)]
    product = [t for t in targets if _is_product_target(t, product_target)]
    if not product:
        found = ", ".join(str(t.get("name", "?")) for t in targets) or "无 targets"
        raise GateError(
            f"覆盖率报告里找不到产品 target {product_target!r}（实际：{found}）；"
            "不能把 SPM/appex 混进总覆盖"
        )

    covered = executable = 0
    for target in product:
        pair = _counts(target) or _files_counts(target)
        if pair is None:
            raise GateError(f"产品 target {product_target!r} 缺可执行行数据")
        covered += pair[0]
        executable += pair[1]
    if executable <= 0:
        raise GateError(f"产品 target {product_target!r} 的 executableLines 为 0")
    return covered, executable, [product_target], "product target"


# ---------------------------------------------------------------- 逐行覆盖


def normalize_line_counts(data) -> dict[int, int]:
    """把 xccov 的逐行 JSON 归一成 {行号: 执行次数}。

    兼容三种形态：[{"line": 1, "count": 1}, …]、{"lines": [...]}、
    {"12": 1} / {"12": {"count": 1}}。行号 0 不合法，丢弃。
    """
    counts: dict[int, int] = {}

    def add(line, count) -> None:
        ln = _as_int(line)
        cnt = _as_int(count)
        if ln is None or cnt is None or ln <= 0:
            return
        counts[ln] = max(counts.get(ln, 0), cnt)

    if isinstance(data, list):
        for item in data:
            if isinstance(item, dict):
                # 归档会显式标 isExecutable=false；这类行永远不计入分母
                if item.get("isExecutable") is False:
                    continue
                add(item.get("line", item.get("lineNumber")),
                    item.get("count", item.get("executionCount")))
    elif isinstance(data, dict):
        if isinstance(data.get("lines"), (list, dict)):
            return normalize_line_counts(data["lines"])
        for key, value in data.items():
            if str(key).isdigit():
                if isinstance(value, dict):
                    add(key, value.get("count", value.get("executionCount")))
                else:
                    add(key, value)
    return counts


def _report_file(report: dict, rel_path: str) -> dict | None:
    want = "/" + rel_path.lstrip("/")
    for target in report.get("targets") or []:
        if not isinstance(target, dict):
            continue
        for entry in target.get("files") or []:
            if not isinstance(entry, dict):
                continue
            path = str(entry.get("path", ""))
            if path and (path == rel_path or path.endswith(want)):
                return entry
    return None


def _xccov_file_lines(xcresult: str, path: str) -> dict[int, int]:
    """单文件逐行查询；查不到返回空 dict（由调用方换路径形式重试）。"""
    proc = subprocess.run(
        ["xcrun", "xccov", "view", "--archive", "--file", path, "--json", xcresult],
        capture_output=True, text=True,
    )
    if proc.returncode != 0:
        return {}
    try:
        return normalize_line_counts(json.loads(proc.stdout))
    except json.JSONDecodeError:
        return {}


def _xccov_archive_lines(xcresult: str, path: str, rel_path: str) -> dict[int, int]:
    """取某文件的逐行执行次数。

    xccov 的 `--file` 对路径形式敏感：只认归档里记录的绝对路径，给仓库相对路径
    会返回 0 退出码 + 空结果（不报错）。因此依次尝试两种路径形式，仍拿不到再
    退回整份归档 JSON 按后缀匹配，避免把路径形式差异误判成「文件未参与编译」。

    归档 JSON 很大（几千个文件），一次 diff 里可能有多份文件都要走这条路，
    所以按 xcresult 路径缓存解析结果，避免重复 dump。
    """
    candidates = [path] if path == rel_path else [path, rel_path]
    for candidate in candidates:
        counts = _xccov_file_lines(xcresult, candidate)
        if counts:
            return counts

    counts = _archive_lookup(_archive_index(xcresult), rel_path)
    if counts:
        return counts
    raise GateError(f"xccov 未返回 {rel_path} 的逐行执行次数（文件可能未参与编译）")


_ARCHIVE_INDEX: dict[str, dict[str, object]] = {}


def _archive_index_from_json(archive: object) -> dict[str, object]:
    """把 xccov 的整份归档归一成 {路径: 逐行数据}。

    兼容两种形态（都在真实 Xcode 上出现过）：
      · 扁平 {"<绝对路径>": [{"line": 1, "executionCount": 0}, …]}（Xcode 16+）
      · 嵌套 {"targets": [{"files": [{"path": …, "lines": […]}]}]}（旧版）
    解析与匹配不依赖 xcrun，可直接单测。
    """
    index: dict[str, object] = {}
    if not isinstance(archive, dict):
        return index
    targets = archive.get("targets")
    if isinstance(targets, list):
        for target in targets:
            if not isinstance(target, dict):
                continue
            for entry in target.get("files") or []:
                if not isinstance(entry, dict):
                    continue
                name = str(entry.get("path") or "")
                if name:
                    index[name] = entry
        return index
    for name, entry in archive.items():
        if isinstance(entry, (list, dict)):
            index[str(name)] = entry
    return index


def _archive_lookup(index: dict[str, object], rel_path: str) -> dict[int, int]:
    """按后缀在归档索引里找目标文件的逐行数据；空 dict 表示没找到。"""
    want = "/" + rel_path.lstrip("/")
    for name, entry in index.items():
        if name and (name == rel_path or name.endswith(want)):
            counts = normalize_line_counts(entry)
            if counts:
                return counts
    return {}


def _archive_index(xcresult: str) -> dict[str, object]:
    """整份归档的路径索引；同一 xcresult 只 dump 一次。"""
    cached = _ARCHIVE_INDEX.get(xcresult)
    if cached is not None:
        return cached
    proc = subprocess.run(
        ["xcrun", "xccov", "view", "--archive", "--json", xcresult],
        capture_output=True, text=True,
    )
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout).strip().splitlines()[:3]
        raise GateError(f"xccov 读取归档失败：{' / '.join(detail)}")
    try:
        archive = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        raise GateError(f"xccov 的归档输出不是 JSON：{exc}") from exc
    index = _archive_index_from_json(archive)
    _ARCHIVE_INDEX[xcresult] = index
    return index

def line_counts_for(report: dict, rel_path: str, xcresult: str,
                    cache: dict[str, dict[int, int]]) -> dict[int, int]:
    if rel_path in cache:
        return cache[rel_path]
    entry = _report_file(report, rel_path)
    counts: dict[int, int] = {}
    if entry is not None and isinstance(entry.get("lines"), (list, dict)):
        counts = normalize_line_counts(entry["lines"])
    if not counts:
        if entry is None:
            raise GateError(
                f"{rel_path} 不在覆盖率报告里（未参与本次编译？），无法判定其新增行覆盖"
            )
        if not xcresult:
            raise GateError(
                f"报告没有 {rel_path} 的逐行数据，且未提供 --xcresult；"
                "diff 覆盖率无法测量（不让它静默通过）"
            )
        executable = _as_int(entry.get("executableLines"))
        if executable == 0:
            # 文件确实参与了编译（在报告里），但没有任何可执行行（如纯协议一致性
            # 声明的 extension）。归档里不会有逐行数据，也没什么可测——按无新增可执行行处理。
            cache[rel_path] = counts
            return counts
        counts = _xccov_archive_lines(
            xcresult, str(entry.get("path") or rel_path), rel_path
        )
    cache[rel_path] = counts
    return counts


# ---------------------------------------------------------------- diff


def git(repo: Path, *args: str) -> subprocess.CompletedProcess:
    return subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True)


def resolve_base(repo: Path, base: str) -> tuple[str | None, str | None]:
    if not base or not base.strip():
        return None, "未提供 base（workflow_dispatch / 本地运行？）"
    value = base.strip()
    if set(value) == {"0"}:
        return None, f"base 为全 0（{value}）：新分支或首次推送没有可比较的历史"
    if not SHA_RE.match(value):
        return None, f"base 不是合法 commit SHA：{value}"
    proc = git(repo, "cat-file", "-e", f"{value}^{{commit}}")
    if proc.returncode != 0:
        return None, f"base {value} 不在本地历史（浅克隆？需 fetch-depth: 0）"
    return value, None


def parse_added_lines(diff_text: str) -> dict[str, list[int]]:
    """解析 git diff -U0，返回 {仓库相对路径: [新侧行号]}。"""
    added: dict[str, list[int]] = {}
    current: str | None = None
    new_line: int | None = None
    for line in diff_text.splitlines():
        if line.startswith("+++ "):
            path = line[4:].strip()
            if path.startswith("b/"):
                path = path[2:]
            current = None if path == "/dev/null" else path
            if current is not None:
                added.setdefault(current, [])
            continue
        match = HUNK_RE.match(line)
        if match:
            new_line = int(match.group(1))
            continue
        if current is None or new_line is None:
            continue
        if line.startswith("+"):
            added[current].append(new_line)
            new_line += 1
        elif line.startswith(" "):
            new_line += 1
        # 减号行与 "No newline" 标记不影响新侧行号
    return added


def diff_added_lines(repo: Path, base: str) -> dict[str, list[int]]:
    proc = git(repo, "diff", "--unified=0", "--no-color", f"{base}...HEAD", "--", *DIFF_PATHS)
    if proc.returncode != 0:
        raise GateError(f"git diff 失败：{(proc.stderr or '').strip()[:500]}")
    return parse_added_lines(proc.stdout)


# ---------------------------------------------------------------- 主流程


def measure(report: dict, repo: Path, base: str, threshold: float,
            xcresult: str, baseline_total: float, product_target: str,
            tolerance: float) -> tuple[bool, bool]:
    """返回 (total_ok, diff_ok)；输入问题抛 GateError。"""
    covered, executable, names, source = total_coverage(report, product_target)
    current = covered / executable * 100.0
    scope = f"，targets：{', '.join(names)}" if names else ""
    print(f"总行覆盖率：{current:.2f}%（{covered}/{executable} 行，{source}{scope}）")

    floor = baseline_total - tolerance
    total_ok = current + EPS >= floor
    if total_ok:
        print(f"✅ 总行覆盖率 {current:.2f}% ≥ 基线 {baseline_total:.2f}%"
              f"（{current - baseline_total:+.2f} pt；允许噪声 {tolerance:.1f} pt）")
    else:
        print(f"❌ 总行覆盖率低于基线：{current:.2f}% < {baseline_total:.2f}%"
              f"（{current - baseline_total:+.2f} pt，允许噪声 {tolerance:.1f} pt）")

    sha, reason = resolve_base(repo, base)
    if sha is None:
        print(f"⏭  SKIP diff 覆盖率：{reason}（总行覆盖率已检查）")
        return total_ok, True

    added = {path: lines for path, lines in diff_added_lines(repo, sha).items() if lines}
    if not added:
        print("✅ diff 覆盖率：Services/Sync 无新增行")
        return total_ok, True

    cache: dict[str, dict[int, int]] = {}
    hit = total = 0
    for path in sorted(added):
        counts = line_counts_for(report, path, xcresult, cache)
        executable_added = [line for line in added[path] if line in counts]
        covered_added = [line for line in executable_added if counts[line] > 0]
        total += len(executable_added)
        hit += len(covered_added)
        skipped = len(added[path]) - len(executable_added)
        detail = f"{path}: {len(covered_added)}/{len(executable_added)} 可执行新增行命中"
        if skipped:
            detail += f"（另有 {skipped} 行非可执行，不计）"
        print(f"  · {detail}")

    if total == 0:
        print("✅ diff 覆盖率：新增行中没有可执行行（空行/注释），diff 覆盖率不适用")
        return total_ok, True

    rate = hit / total * 100.0
    diff_ok = rate + EPS >= threshold
    verdict = "✅" if diff_ok else "❌"
    print(f"{verdict} diff 覆盖率（Services/Sync 新增可执行行）："
          f"{rate:.2f}%（{hit}/{total}）阈值 {threshold:.2f}%")
    return total_ok, diff_ok


def run_gate(args: argparse.Namespace) -> int:
    report = load_json(Path(args.report))
    baseline_total, baseline_diff, tolerance = load_baseline(Path(args.baseline))

    threshold = args.diff_threshold if args.diff_threshold is not None else baseline_diff
    if not 0.0 <= threshold <= 100.0:
        raise GateError(f"--diff-threshold 越界（0–100）：{threshold}")

    repo = Path(args.repo).resolve()
    total_ok, diff_ok = measure(report, repo, args.base, threshold,
                                args.xcresult, baseline_total, args.product_target, tolerance)

    if args.print_current:
        print("（--print-current：仅测量/打印，不判定，也不影响退出码）")
        return 0
    return 0 if (total_ok and diff_ok) else 1


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="CI 覆盖率闸门：总行覆盖棘轮 + Services/Sync 新增行 diff 覆盖",
    )
    parser.add_argument("--report", help="xcrun xccov view --report --json 的输出 JSON")
    parser.add_argument("--baseline", default=str(DEFAULT_BASELINE),
                        help="基线 JSON（默认 scripts/coverage-baseline.json）")
    parser.add_argument("--base", default="", help="diff 基线 commit（push: github.event.before）")
    parser.add_argument("--diff-threshold", type=float, default=None,
                        help="diff 覆盖率阈值（默认取基线 diffThreshold）")
    parser.add_argument("--xcresult", default="",
                        help="测试 result bundle（用于 xccov 取逐行执行次数）")
    parser.add_argument("--product-target", default=DEFAULT_PRODUCT_TARGET,
                        help="只计入该产品 target 的总覆盖（默认 TingFi.app）")
    parser.add_argument("--repo", default=".", help="仓库根（默认当前目录）")
    parser.add_argument("--print-current", action="store_true",
                        help="只测量/打印当前值，不判定（校准用，CI 禁用）")
    parser.add_argument("--selftest", action="store_true",
                        help="用合成数据自证判据（不需要模拟器）")
    args = parser.parse_args(argv)

    if args.selftest:
        return selftest()
    if not args.report:
        parser.print_usage(sys.stderr)
        print("❌ 缺少 --report（或用 --selftest）", file=sys.stderr)
        return 2
    try:
        return run_gate(args)
    except GateError as exc:
        print(f"❌ {exc}")
        return 1


# ---------------------------------------------------------------- 自测


def _capture(argv: list[str]) -> tuple[int, str]:
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        code = main(argv)
    return code, buf.getvalue()


def _report_json(app_covered: int, app_executable: int, files: list[dict]) -> dict:
    ratio = app_covered / app_executable if app_executable else 0.0
    return {
        "coveredLines": app_covered,
        "executableLines": app_executable,
        "lineCoverage": ratio,
        "targets": [
            {
                "name": "TingFi.app",
                "coveredLines": app_covered,
                "executableLines": app_executable,
                "lineCoverage": ratio,
                "files": files,
            },
            # SPM 包故意给极低覆盖：若被计入，TingFi.app 的 40% 会被稀释成个位数。
            {
                "name": "GRDB",
                "coveredLines": 5,
                "executableLines": 1000,
                "lineCoverage": 0.005,
                "files": [],
            },
            # 测试 bundle 故意给 100%：若没被排除，总覆盖率会被稀释成中间值。
            {
                "name": "TingFiTests.xctest",
                "coveredLines": 50,
                "executableLines": 50,
                "lineCoverage": 1.0,
                "files": [],
            },
        ],
    }


def _file_entry(path: Path, counts: list[int]) -> dict:
    hit = sum(1 for c in counts if c > 0)
    return {
        "path": str(path),
        "coveredLines": hit,
        "executableLines": len(counts),
        "lineCoverage": (hit / len(counts)) if counts else 0.0,
        "lines": [{"line": i + 1, "count": c} for i, c in enumerate(counts)],
    }


def _git_env() -> dict:
    env = dict(os.environ)
    env.update({
        "GIT_AUTHOR_NAME": "coverage-gate-selftest",
        "GIT_AUTHOR_EMAIL": "selftest@example.com",
        "GIT_COMMITTER_NAME": "coverage-gate-selftest",
        "GIT_COMMITTER_EMAIL": "selftest@example.com",
    })
    return env


def _git(repo: Path, *args: str) -> str:
    proc = subprocess.run(["git", "-C", str(repo), *args],
                          capture_output=True, text=True, env=_git_env())
    if proc.returncode != 0:
        raise GateError(f"selftest git {' '.join(args)} 失败：{proc.stderr.strip()}")
    return proc.stdout.strip()


def selftest() -> int:
    base = Path(tempfile.mkdtemp(prefix="coverage-gate-selftest-"))
    failures: list[str] = []

    def expect(name: str, code: int, want: int, output: str = "", contains: str = "") -> None:
        ok = code == want and (contains in output if contains else True)
        mark = "✅" if ok else "❌"
        extra = ""
        if code != want:
            extra += f"（实际退出码 {code}，期望 {want}）"
        if contains and contains not in output:
            extra += f"（输出缺少 {contains!r}）"
        print(f"  {mark} {name}{extra}")
        if not ok:
            failures.append(name)

    try:
        repo = base / "repo"
        (repo / "TingFi" / "Services").mkdir(parents=True)
        (repo / "TingFi" / "Sync").mkdir(parents=True)
        (repo / "TingFi" / "Other").mkdir(parents=True)

        # 桩仓库断言（守则 §3：破坏性自测只能打 /tmp 桩仓库）
        _git(repo, "init", "-q")
        top = Path(_git(repo, "rev-parse", "--show-toplevel")).resolve()
        if top != repo.resolve():
            print(f"❌ selftest 桩仓库断言失败：{top} != {repo}")
            return 1

        nl = chr(10)
        foo = repo / "TingFi" / "Services" / "Foo.swift"
        bar = repo / "TingFi" / "Other" / "Bar.swift"
        foo.write_text(nl.join(["import Foundation", "let a = 1", "let b = 2",
                                "let c = 3", "let d = 4", ""]), encoding="utf-8")
        bar.write_text("let outside = 0" + nl, encoding="utf-8")
        _git(repo, "add", "-A")
        _git(repo, "commit", "-qm", "base")
        rev1 = _git(repo, "rev-parse", "HEAD")

        # 追加 10 行（都在 Services/Foo.swift；TingFi/Other 的改动不得计入）
        added_lines = [f"let added{i} = {i}" for i in range(1, 11)]
        foo.write_text(foo.read_text(encoding="utf-8") + nl.join(added_lines) + nl,
                       encoding="utf-8")
        bar.write_text(bar.read_text(encoding="utf-8") + "let outside2 = 2" + nl,
                       encoding="utf-8")
        _git(repo, "add", "-A")
        _git(repo, "commit", "-qm", "feature")
        rev2 = _git(repo, "rev-parse", "HEAD")

        # 归档解析（真实 Xcode 16 的归档是扁平 {绝对路径: 逐行列表}，旧版是
        # {"targets": [...]}）。Q5 只按旧版写，回退分支一进就抛「文件可能未参与编译」，
        # 而且自测把整个函数打桩掉，根本没覆盖解析。这里直接测解析+匹配。
        flat_archive = {
            "/build/checkout/TingFi/Services/EQ/Foo.swift": [
                {"line": 1, "isExecutable": False, "executionCount": 0},
                {"line": 2, "isExecutable": True, "executionCount": 3},
                {"line": 3, "isExecutable": True, "executionCount": 0},
            ],
            "/build/checkout/TingFi/Other/Bar.swift": [
                {"line": 1, "isExecutable": True, "executionCount": 1},
            ],
        }
        nested_archive = {
            "targets": [
                {"files": [
                    {"path": "/build/checkout/TingFi/Services/Foo2.swift",
                     "lines": [{"line": 5, "count": 2}]},
                ]},
            ],
        }
        flat_counts = _archive_lookup(_archive_index_from_json(flat_archive), "TingFi/Services/EQ/Foo.swift")
        nested_counts = _archive_lookup(_archive_index_from_json(nested_archive), "TingFi/Services/Foo2.swift")
        checks = [
            ("扁平归档按后缀匹配到逐行数据", flat_counts == {2: 3, 3: 0}),
            ("嵌套归档（旧版 targets）仍可用", nested_counts == {5: 2}),
            ("归档里没有的文件返回空（不误判为已覆盖）",
             _archive_lookup(_archive_index_from_json(flat_archive), "TingFi/Nope.swift") == {}),
        ]
        for label, ok in checks:
            print(("  ✅ " if ok else "  ❌ ") + label)
            if not ok:
                failures.append(label)
        zero_report = _report_json(40, 100, [{
            "path": str(foo),
            "coveredLines": 0,
            "executableLines": 0,
            "lineCoverage": 0.0,
        }])
        def boom(*_a, **_k):
            raise AssertionError("零可执行行不应去查归档")
        original_archive = globals()["_xccov_archive_lines"]
        globals()["_xccov_archive_lines"] = boom
        try:
            zero_counts = line_counts_for(zero_report, str(foo), "/nonexistent.xcresult", {})
            zero_ok = zero_counts == {}
        except Exception as exc:
            zero_counts = f"{type(exc).__name__}: {exc}"
            zero_ok = False
        finally:
            globals()["_xccov_archive_lines"] = original_archive
        print(("  ✅ " if zero_ok else "  ❌ ") + f"可执行行为 0 的文件不查归档、不算未覆盖（{zero_counts}）")
        if not zero_ok:
            failures.append("零可执行行")
        baseline = base / "baseline.json"
        baseline.write_text(json.dumps({
            "totalLineCoverage": 39.0,
            "diffThreshold": 60,
            "tolerancePoints": 1.0,
            "updatedAt": "2026-12-05",
            "source": "selftest",
        }), encoding="utf-8")

        def write_report(name: str, covered: int, executable: int,
                         counts: list[int]) -> Path:
            path = base / name
            path.write_text(json.dumps(_report_json(
                covered, executable, [_file_entry(foo, counts)]
            )), encoding="utf-8")
            return path

        # Foo.swift 共 15 行；1-5 是基线，6-15 是本次新增。
        pass_report = write_report("pass.json", 40, 100, [1] * 15)
        low_report = write_report("low.json", 30, 100, [1] * 15)
        diff_bad = write_report("diff-bad.json", 40, 100,
                                [1] * 5 + [1, 1, 1, 1, 1, 0, 0, 0, 0, 0])
        diff_good = write_report("diff-good.json", 40, 100,
                                 [1] * 5 + [1, 1, 1, 1, 1, 1, 1, 0, 0, 0])
        zero_counts = write_report("zero.json", 40, 100, [0] * 15)

        def argv(report: Path, sha: str = "", extra: list[str] | None = None) -> list[str]:
            return ["--report", str(report), "--baseline", str(baseline),
                    "--base", sha, "--repo", str(repo)] + (extra or [])

        print("1) 总覆盖达标 → 绿；SPM 包低覆盖不得稀释产品 target")
        code, out = _capture(argv(pass_report))
        expect("总覆盖 40.00% ≥ 基线 39.00%，GRDB 不计入", code, 0, out)

        print("2) 总覆盖低于基线 → 红")
        code, out = _capture(argv(low_report))
        expect("总覆盖 30.00% < 基线 39.00% 必须红", code, 1, out, "低于基线")

        print("3) 测试 bundle 不计入：30% 产品覆盖不得被 100% 测试 target 稀释成 53%")
        code, _ = _capture(argv(low_report))
        expect("测试 target 已被排除", code, 1)

        print("4) diff 覆盖率 50% < 60% → 红")
        code, out = _capture(argv(diff_bad, rev1))
        expect("Services 新增行 5/10 必须红", code, 1, out, "diff 覆盖率")

        print("5) diff 覆盖率 70% ≥ 60% → 绿；Other/ 的改动不计入")
        code, out = _capture(argv(diff_good, rev1))
        expect("Services 新增行 7/10 通过", code, 0, out)

        print("6) base == HEAD（无 diff）→ 绿")
        code, out = _capture(argv(pass_report, rev2))
        expect("无新增行时 diff 不误红", code, 0, out, "无新增行")

        print("7) base 全 0 → diff SKIP，总覆盖仍判定")
        code, out = _capture(argv(pass_report, "0" * 40))
        expect("全 0 base 打印 SKIP 且不误红", code, 0, out, "SKIP")
        code, out = _capture(argv(low_report, "0" * 40))
        expect("SKIP diff 时总覆盖红仍然红", code, 1, out, "SKIP")

        print("8) base 不存在（浅克隆）→ SKIP，不误红")
        code, out = _capture(argv(pass_report, "deadbeefdeadbeef"))
        expect("未知 base 打印 SKIP", code, 0, out, "SKIP")

        print("9) 坏 JSON / 缺报告 / 缺基线字段 → fail-closed")
        broken = base / "broken.json"
        broken.write_text("{not json", encoding="utf-8")
        code, _ = _capture(argv(broken))
        expect("坏 JSON → 红", code, 1)

        code, _ = _capture(["--report", str(base / "nope.json"),
                            "--baseline", str(baseline), "--repo", str(repo)])
        expect("报告不存在 → 红", code, 1)

        bad_baseline = base / "baseline-missing-key.json"
        bad_baseline.write_text(json.dumps({"diffThreshold": 60}), encoding="utf-8")
        code, _ = _capture(["--report", str(pass_report),
                            "--baseline", str(bad_baseline), "--repo", str(repo)])
        expect("基线缺 totalLineCoverage → 红", code, 1)

        no_baseline = base / "baseline-absent.json"
        code, _ = _capture(["--report", str(pass_report),
                            "--baseline", str(no_baseline), "--repo", str(repo)])
        expect("基线文件缺失 → 红", code, 1)

        print("10) 报告无逐行数据且无 --xcresult → 无法测量（红，不静默通过）")
        flat = base / "flat.json"
        flat.write_text(json.dumps(_report_json(40, 100, [
            {"path": str(foo), "coveredLines": 5, "executableLines": 15, "lineCoverage": 0.33}
        ])), encoding="utf-8")
        code, out = _capture(argv(flat, rev1))
        expect("缺逐行数据 → 红", code, 1, out, "--xcresult")

        print("11) 新增行全部未命中 → 红")
        code, out = _capture(argv(zero_counts, rev1))
        expect("新增行 0/10 → 红", code, 1, out)

        print("12) --print-current 只打印不判定")
        code, out = _capture(argv(low_report, rev2, ["--print-current"]))
        expect("校准模式即使低于基线也退出 0", code, 0, out, "仅测量")

        print("13) 没有产品 target 时 fail-closed，绝不退回含 SPM 的顶层合计")
        top_only = base / "top.json"
        top_only.write_text(json.dumps({"coveredLines": 41, "executableLines": 100,
                                        "lineCoverage": 0.41}), encoding="utf-8")
        code, out = _capture(["--report", str(top_only), "--baseline", str(baseline),
                              "--base", "", "--repo", str(repo)])
        expect("缺产品 target → 红", code, 1, out, "找不到产品 target")
    except GateError as exc:
        print(f"❌ selftest 环境异常：{exc}")
        return 1
    finally:
        shutil.rmtree(base, ignore_errors=True)

    if failures:
        print(f"❌ selftest 失败 {len(failures)} 项：{'；'.join(failures)}")
        return 1
    print("✅ selftest 全过（达标绿 / 总覆盖红 / diff 红绿 / 无 diff 绿 / SKIP / 坏输入红）")
    return 0


if __name__ == "__main__":
    sys.exit(main())
