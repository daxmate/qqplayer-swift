#!/usr/bin/env python3
"""TingFi 第三方许可清单：漂移检查 / 生成器 / 自检。

事实源是 docs/third-party-licenses.json；THIRD-PARTY-NOTICES.md 由本脚本渲染，
禁止手写（CI 会比对生成物是否过期）。

用法：
    python3 scripts/check-third-party-licenses.py                 # --check（默认）
    python3 scripts/check-third-party-licenses.py --emit          # 重新生成 THIRD-PARTY-NOTICES.md
    python3 scripts/check-third-party-licenses.py --selftest      # 合成 fixture 验证每条规则都能变红

--check 不依赖构建产物：只读 Package.resolved 与 JSON。只有 checkouts 目录存在时，
才额外核对每个组件的许可文件存在且许可标识不矛盾；找不到 checkouts 时明确打印 skip。
本脚本只做事实登记与机器一致性校验，不构成法律意见。"""

from __future__ import annotations

import argparse
import json
import shutil
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_MANIFEST = ROOT / "docs/third-party-licenses.json"
DEFAULT_RESOLVED = ROOT / "TingFi.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
DEFAULT_NOTICES = ROOT / "THIRD-PARTY-NOTICES.md"
DEFAULT_CHECKOUTS = ROOT / "build/SourcePackagesShared/checkouts"

# 反引号：源码里不写字面量，避免编辑器 / 渲染器把它当代码块起点。
TICK = chr(96)

REQUIRED_KEYS = ("name", "version", "license", "source", "scope", "requiresLegalReview")
VALID_SCOPES = ("spm", "vendored")

# 许可标识 -> 许可证正文里必须出现的片段（每组至少命中一个）。
# 只用于「不矛盾」的粗筛，不能替代人工/法务核对。
SPDX_MARKERS = {
    "MIT": [["permission is hereby granted, free of charge"]],
    "Apache-2.0": [["apache license"], ["version 2.0"]],
    "BSD-3-Clause": [["redistribution and use in source and binary forms"], ["neither the name"]],
    "BSD-2-Clause": [["redistribution and use in source and binary forms"]],
    "LGPL-2.0": [["library general public license"], ["version 2"]],
    "LGPL-2.1": [["lesser general public license"], ["version 2.1"]],
    "LGPL-3.0": [["lesser general public license"], ["version 3"]],
    "GPL-2.0": [["gnu general public license"], ["version 2"]],
    "GPL-3.0": [["gnu general public license"], ["version 3"]],
    "MPL-1.1": [["mozilla public license"], ["version 1.1"]],
    "MPL-2.0": [["mozilla public license"], ["version 2.0"]],
    "Boost-1.0": [["boost software license"]],
    "Zlib": [["permission is granted to anyone to use this software"]],
    "blessing": [["disclaims copyright"]],
}
# 某些标识必须「不出现」的片段（用于区分 BSD-2 与 BSD-3）。
SPDX_FORBIDDEN = {"BSD-2-Clause": ["neither the name"]}
# 无 SPDX 标准标识：只核对文件存在，不做正文比对。
SPDX_UNVERIFIABLE = {"NOASSERTION"}


class ManifestError(Exception):
    """清单结构错误（不是漂移，属于数据本身有问题）。"""


# ---------------------------------------------------------------- 基础工具


def normalize_source(url: str) -> str:
    """把仓库 URL 归一成可比较的键。"""
    key = (url or "").strip().rstrip("/").lower()
    if key.endswith(".git"):
        key = key[:-4]
    return key


def source_basename(url: str) -> str:
    """取 URL 最后一段作为 checkout 目录名。"""
    return normalize_source(url).rsplit("/", 1)[-1]


def spdx_parts(expr: str) -> list[str]:
    """把 'A AND B' 拆成单个标识，并去掉 -only / -or-later 后缀。"""
    parts = []
    for raw in expr.split(" AND "):
        token = raw.strip()
        for suffix in ("-or-later", "-only"):
            if token.endswith(suffix):
                token = token[: -len(suffix)]
        parts.append(token)
    return parts


def component_repo(component: dict, by_name: dict[str, dict]) -> str:
    """组件对应的 checkout 目录名（vendored 取所属包）。"""
    if component["scope"] == "vendored":
        return source_basename(by_name[component["parent"]]["source"])
    return source_basename(component["source"])


# ---------------------------------------------------------------- 清单加载


def load_manifest(path: Path) -> list[dict]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError as exc:
        raise ManifestError(f"清单不存在：{path}") from exc
    except json.JSONDecodeError as exc:
        raise ManifestError(f"清单不是合法 JSON：{path}：{exc}") from exc

    components = data.get("components") if isinstance(data, dict) else None
    if not isinstance(components, list) or not components:
        raise ManifestError("清单缺少非空的 components 数组")

    by_name: dict[str, dict] = {}
    for index, item in enumerate(components):
        where = f"components[{index}]"
        if not isinstance(item, dict):
            raise ManifestError(f"{where} 不是对象")
        for key in REQUIRED_KEYS:
            if key not in item:
                raise ManifestError(f"{where} 缺少字段 {key}")
        for key in ("name", "version", "license", "source", "scope"):
            if not isinstance(item[key], str) or not item[key].strip():
                raise ManifestError(f"{where}.{key} 必须是非空字符串")
        if not isinstance(item["requiresLegalReview"], bool):
            raise ManifestError(f"{where}.requiresLegalReview 必须是布尔值")
        name = item["name"]
        if name in by_name:
            raise ManifestError(f"组件名重复：{name}")
        if item["scope"] not in VALID_SCOPES:
            raise ManifestError(f"{name}: scope 必须是 {VALID_SCOPES}，实际 {item['scope']!r}")
        files = item.get("licenseFiles")
        if not isinstance(files, list) or not files or not all(isinstance(f, str) and f for f in files):
            raise ManifestError(f"{name}: licenseFiles 必须是非空字符串数组")
        if item["scope"] == "vendored" and not isinstance(item.get("parent"), str):
            raise ManifestError(f"{name}: vendored 组件必须填 parent")
        if item["scope"] == "spm" and item.get("parent") is not None:
            raise ManifestError(f"{name}: spm 组件不应填 parent")
        by_name[name] = item

    for item in components:
        if item["scope"] == "vendored":
            parent = item["parent"]
            if parent not in by_name:
                raise ManifestError(f"{item['name']}: parent {parent!r} 不在清单里")
            if by_name[parent]["scope"] != "spm":
                raise ManifestError(f"{item['name']}: parent {parent!r} 必须是 spm 组件")
    return components


def load_pins(path: Path) -> list[dict]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError as exc:
        raise SystemExit(f"[third-party-licenses] 找不到 Package.resolved：{path}") from exc
    except json.JSONDecodeError as exc:
        raise SystemExit(f"[third-party-licenses] Package.resolved 不是合法 JSON：{exc}") from exc

    pins = data.get("pins") if isinstance(data, dict) else None
    if pins is None and isinstance(data, dict):
        pins = (data.get("object") or {}).get("pins")
    if not isinstance(pins, list):
        raise SystemExit("[third-party-licenses] Package.resolved 缺少 pins 数组")

    result = []
    for pin in pins:
        state = pin.get("state") or {}
        result.append(
            {
                "identity": pin.get("identity") or pin.get("package") or "?",
                "location": pin.get("location") or "",
                "version": state.get("version") or "",
                "revision": state.get("revision") or "",
            }
        )
    return result


# ---------------------------------------------------------------- 检查


def check_paths(manifest_path: Path, resolved_path: Path, checkouts_dir: Path, notices_path: Path):
    """返回 (problems, notes, components)。problems 非空即为红。"""
    components = load_manifest(manifest_path)
    by_name = {c["name"]: c for c in components}
    pins = load_pins(resolved_path)
    problems: list[str] = []
    notes: list[str] = []

    spm = [c for c in components if c["scope"] == "spm"]
    vendored = [c for c in components if c["scope"] == "vendored"]

    # ① Package.resolved <-> 清单（spm 条目）双向一致
    pin_by_key = {}
    for pin in pins:
        key = normalize_source(pin["location"]) or pin["identity"].lower()
        if key in pin_by_key:
            problems.append(f"Package.resolved 中 location 重复：{pin['location']}")
        pin_by_key[key] = pin

    entry_by_key: dict[str, dict] = {}
    for item in spm:
        key = normalize_source(item["source"])
        if key in entry_by_key:
            problems.append(f"清单中 source 重复：{item['source']}（{entry_by_key[key]['name']} / {item['name']}）")
        entry_by_key[key] = item

    for key, pin in pin_by_key.items():
        item = entry_by_key.get(key)
        if item is None:
            problems.append(
                f"Package.resolved 中的依赖未登记：{pin['identity']} {pin['version']}（{pin['location']}）"
            )
        elif item["version"] != pin["version"]:
            problems.append(
                f"版本不一致：{item['name']} 清单 {item['version']} 与 Package.resolved {pin['version']} 不符"
            )

    for key, item in entry_by_key.items():
        if key not in pin_by_key:
            problems.append(f"清单条目在 Package.resolved 中不存在：{item['name']}（{item['source']}）")

    # ② 许可文件（仅在 checkouts 存在时）
    if not checkouts_dir.is_dir():
        notes.append(f"跳过许可文件核对：未找到 checkouts 目录 {checkouts_dir}（不影响结论）")
    else:
        checked = 0
        for item in components:
            repo = component_repo(item, by_name)
            base = checkouts_dir / repo
            if not base.is_dir():
                problems.append(f"缺少 checkout：{repo}（组件 {item['name']}）")
                continue
            texts = []
            for rel in item["licenseFiles"]:
                target = base / rel
                if not target.is_file():
                    problems.append(f"许可文件缺失：{repo}/{rel}（组件 {item['name']}）")
                    continue
                texts.append(target.read_text(encoding="utf-8", errors="replace").lower())
            if len(texts) != len(item["licenseFiles"]):
                continue
            problems.extend(verify_license_text(item, "\n".join(texts)))
            checked += 1
        notes.append(f"许可文件核对：{checked}/{len(components)} 个组件通过")

    # ③ 生成物不得过期
    expected = render(components)
    if not notices_path.is_file():
        problems.append(f"生成物缺失：{notices_path}（跑 --emit 生成）")
    elif notices_path.read_text(encoding="utf-8") != expected:
        problems.append(f"生成物过期：{notices_path} 与清单渲染结果不一致（跑 --emit 重新生成）")

    notes.insert(
        0,
        f"清单：{len(spm)} 个 SPM 依赖（直接 {sum(1 for c in spm if c.get('direct'))}）"
        f" + {len(vendored)} 个源码内置组件",
    )
    return problems, notes, components


def verify_license_text(item: dict, text: str) -> list[str]:
    """按许可标识粗筛正文，返回矛盾项。"""
    problems = []
    for token in spdx_parts(item["license"]):
        if token in SPDX_UNVERIFIABLE:
            continue
        markers = SPDX_MARKERS.get(token)
        if markers is None:
            problems.append(f"未知许可标识无法核验：{item['name']} -> {token}")
            continue
        missing = [alts[0] for alts in markers if not any(alt in text for alt in alts)]
        if missing:
            problems.append(f"许可标识与许可文件矛盾：{item['name']} 标为 {token}，文件缺少 {missing[0]!r}")
        for forbidden in SPDX_FORBIDDEN.get(token, []):
            if forbidden in text:
                problems.append(f"许可标识与许可文件矛盾：{item['name']} 标为 {token}，文件含 {forbidden!r}")
    return problems


# ---------------------------------------------------------------- 渲染


def review_reason(license_expr: str) -> str:
    if "LGPL" in license_expr:
        return "LGPL 组件的链接 / 分发义务待确认"
    if "MPL" in license_expr:
        return "弱著佐权（按文件）条款与 GPL 组合的适用性待确认"
    return "非 SPDX 标准许可，需人工核对原文"


def render(components: list[dict]) -> str:
    spm = sorted((c for c in components if c["scope"] == "spm"), key=lambda c: c["name"].lower())
    vendored = sorted(
        (c for c in components if c["scope"] == "vendored"),
        key=lambda c: (c["parent"].lower(), c["name"].lower()),
    )
    review = sorted((c for c in components if c["requiresLegalReview"]), key=lambda c: c["name"].lower())
    lgpl = sorted((c for c in components if "LGPL" in c["license"]), key=lambda c: c["name"].lower())
    noted = sorted((c for c in components if c.get("notes")), key=lambda c: c["name"].lower())
    direct_count = sum(1 for c in spm if c.get("direct"))

    lines = [
        "# 第三方许可清单（THIRD-PARTY NOTICES）",
        "",
        f"> 本文件由 {TICK}scripts/check-third-party-licenses.py --emit{TICK} 从",
        f"> {TICK}docs/third-party-licenses.json{TICK} 生成，**请勿手工编辑**。",
        "> 修改清单请改 JSON，再重跑 --emit；CI 会校验本文件与 JSON 是否一致。",
        "",
        "本仓库整体许可见 [LICENSE](LICENSE)，项目来源与上游附加许可见 [NOTICE.md](NOTICE.md)。",
        "",
        "> ⚠️ 本清单只做**事实登记**（组件、版本、许可标识），**不构成法律意见**。",
        "> 分发前请由法务复核下方「需法务确认」列出的组件。",
        "",
        "## 概览",
        "",
        f"- SPM 依赖：{len(spm)} 个（直接 {direct_count} 个，传递 {len(spm) - direct_count} 个）",
        f"- 源码内置（vendored）：{len(vendored)} 个",
        f"- 需法务确认：{len(review)} 个",
        "",
        "## SPM 依赖",
        "",
        "| 组件 | 版本 | 许可 | 依赖类型 | 来源 |",
        "|---|---|---|---|---|",
    ]
    for c in spm:
        kind = "直接" if c.get("direct") else "传递"
        lines.append(f"| {c['name']} | {c['version']} | {c['license']} | {kind} | {c['source']} |")

    lines += [
        "",
        "## 源码内置组件（vendored）",
        "",
        "| 组件 | 许可 | 所属包 | 许可文件 |",
        "|---|---|---|---|",
    ]
    for c in vendored:
        files = "、".join(f"{TICK}{f}{TICK}" for f in c["licenseFiles"])
        lines.append(f"| {c['name']} | {c['license']} | {c['parent']} | {files} |")

    lines += [
        "",
        "## 需法务确认（requiresLegalReview）",
        "",
        "以下组件在 JSON 里标记 requiresLegalReview: true。**此处不作任何兼容性结论**，"
        "分发前需法务确认：",
        "",
    ]
    for c in review:
        lines.append(f"- **{c['name']}** {c['version']} — {c['license']} — {review_reason(c['license'])}")

    lines += [
        "",
        "## LGPL 静态链接提示",
        "",
        "本 App 的二进制以静态方式链接了下列 **LGPL** 组件（含 XCFramework 包内的上游 C 库）。",
        "LGPL 对静态链接通常有源码提供 / 可重新链接等义务，**本清单不作结论**，"
        "分发前（含 App Store 场景）需法务确认合规路径。",
        "",
    ]
    for c in lgpl:
        lines.append(f"- **{c['name']}** {c['version']} — {c['license']}")

    if noted:
        lines += ["", "## 备注", ""]
        for c in noted:
            lines.append(f"- **{c['name']}**：{c['notes']}")

    lines += [
        "",
        "---",
        "",
        f"生成命令：{TICK}python3 scripts/check-third-party-licenses.py --emit{TICK}",
        "",
    ]
    return "\n".join(lines)


# ---------------------------------------------------------------- 子命令


def emit(manifest_path: Path, notices_path: Path) -> int:
    components = load_manifest(manifest_path)
    text = render(components)
    notices_path.parent.mkdir(parents=True, exist_ok=True)
    notices_path.write_text(text, encoding="utf-8")
    print(f"[third-party-licenses] 已生成 {notices_path}（{len(components)} 个组件）")
    return 0


def check(manifest_path: Path, resolved_path: Path, checkouts_dir: Path, notices_path: Path) -> int:
    problems, notes, _components = check_paths(manifest_path, resolved_path, checkouts_dir, notices_path)
    for note in notes:
        print(f"[third-party-licenses] {note}")
    if problems:
        print(f"[third-party-licenses] FAIL：{len(problems)} 处不一致", file=sys.stderr)
        for problem in problems:
            print(f"  - {problem}", file=sys.stderr)
        return 1
    print("[third-party-licenses] OK：清单与 Package.resolved / 许可文件 / 生成物一致")
    return 0


# ---------------------------------------------------------------- 自检

FIXTURE_RESOLVED = """{
  "originHash": "fixture",
  "pins": [
    {
      "identity": "alpha",
      "kind": "remoteSourceControl",
      "location": "https://example.test/Alpha",
      "state": { "revision": "1111", "version": "1.0.0" }
    }
  ],
  "version": 3
}
"""

FIXTURE_MANIFEST = {
    "schemaVersion": 1,
    "components": [
        {
            "name": "Alpha",
            "version": "1.0.0",
            "license": "MIT",
            "source": "https://example.test/Alpha",
            "scope": "spm",
            "direct": True,
            "licenseFiles": ["LICENSE.txt"],
            "requiresLegalReview": False,
        },
        {
            "name": "Beta",
            "version": "unversioned",
            "license": "MIT",
            "source": "https://example.test/Alpha (vendored)",
            "scope": "vendored",
            "parent": "Alpha",
            "licenseFiles": ["Source/beta/LICENSE"],
            "requiresLegalReview": False,
        },
    ],
}

FIXTURE_LICENSE = "MIT License\n\nPermission is hereby granted, free of charge, to any person obtaining a copy\n"


def build_fixture(base: Path) -> dict[str, Path]:
    (base / "docs").mkdir(parents=True, exist_ok=True)
    checkouts = base / "checkouts"
    (checkouts / "Alpha" / "Source" / "beta").mkdir(parents=True, exist_ok=True)
    (checkouts / "Alpha" / "LICENSE.txt").write_text(FIXTURE_LICENSE, encoding="utf-8")
    (checkouts / "Alpha" / "Source" / "beta" / "LICENSE").write_text(FIXTURE_LICENSE, encoding="utf-8")
    manifest = base / "docs/third-party-licenses.json"
    manifest.write_text(json.dumps(FIXTURE_MANIFEST, ensure_ascii=False, indent=2), encoding="utf-8")
    resolved = base / "Package.resolved"
    resolved.write_text(FIXTURE_RESOLVED, encoding="utf-8")
    notices = base / "THIRD-PARTY-NOTICES.md"
    notices.write_text(render(FIXTURE_MANIFEST["components"]), encoding="utf-8")
    return {"manifest": manifest, "resolved": resolved, "checkouts": checkouts, "notices": notices}


def selftest() -> int:
    failures = 0
    base = Path(tempfile.mkdtemp(prefix="tingfi-lic-"))
    try:
        paths = build_fixture(base / "base")

        def run(**overrides):
            data = dict(paths, **overrides)
            problems, _notes, _components = check_paths(
                data["manifest"], data["resolved"], data["checkouts"], data["notices"]
            )
            return problems

        def report(name: str, problems: list[str], expect):
            nonlocal failures
            if expect is None:
                ok = not problems
                detail = "基线应为绿" if not ok else ""
            else:
                hit = [p for p in problems if expect in p]
                ok = bool(hit)
                detail = f"未命中 {expect!r}；实际 {problems}" if not ok else hit[0]
            print(f"  {'PASS' if ok else 'FAIL'} {name}：{detail}")
            if not ok:
                failures += 1

        report("基线全绿", run(), None)

        # ① 新增未登记 pin
        case = build_fixture(base / "unregistered")
        resolved = json.loads(case["resolved"].read_text(encoding="utf-8"))
        resolved["pins"].append(
            {
                "identity": "gamma",
                "kind": "remoteSourceControl",
                "location": "https://example.test/Gamma",
                "state": {"revision": "2222", "version": "2.0.0"},
            }
        )
        case["resolved"].write_text(json.dumps(resolved), encoding="utf-8")
        report("新增未登记 pin 变红", run(**case), "未登记")

        # ② 版本漂移
        case = build_fixture(base / "version-drift")
        case["resolved"].write_text(FIXTURE_RESOLVED.replace('"1.0.0"', '"1.0.1"'), encoding="utf-8")
        report("版本漂移变红", run(**case), "版本不一致")

        # ③ 许可缺失
        case = build_fixture(base / "missing-license")
        (case["checkouts"] / "Alpha" / "Source" / "beta" / "LICENSE").unlink()
        report("许可文件缺失变红", run(**case), "许可文件缺失")

        # ④ 生成物过期
        case = build_fixture(base / "stale-notices")
        case["notices"].write_text("# stale\n", encoding="utf-8")
        report("生成物过期变红", run(**case), "生成物过期")

        # ⑤ 条目无 pin
        case = build_fixture(base / "stale-entry")
        manifest = json.loads(case["manifest"].read_text(encoding="utf-8"))
        manifest["components"].append(
            {
                "name": "Delta",
                "version": "3.0.0",
                "license": "MIT",
                "source": "https://example.test/Delta",
                "scope": "spm",
                "direct": False,
                "licenseFiles": ["LICENSE"],
                "requiresLegalReview": False,
            }
        )
        case["manifest"].write_text(json.dumps(manifest, ensure_ascii=False), encoding="utf-8")
        report("清单条目无 pin 变红", run(**case), "不存在")

        # ⑥ 许可标识与正文矛盾
        case = build_fixture(base / "license-mismatch")
        (case["checkouts"] / "Alpha" / "LICENSE.txt").write_text("Apache License\nVersion 2.0\n", encoding="utf-8")
        report("许可标识与文件矛盾变红", run(**case), "矛盾")
    finally:
        shutil.rmtree(base, ignore_errors=True)

    print(f"[third-party-licenses] selftest {'OK' if failures == 0 else f'{failures} 项失败'}")
    return 0 if failures == 0 else 1


# ---------------------------------------------------------------- 入口


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description="TingFi 第三方许可清单检查 / 生成 / 自检")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="校验漂移（默认）")
    mode.add_argument("--emit", action="store_true", help="从 JSON 重新生成 THIRD-PARTY-NOTICES.md")
    mode.add_argument("--selftest", action="store_true", help="用 /tmp fixture 验证每条规则都能变红")
    parser.add_argument("--json", type=Path, default=DEFAULT_MANIFEST, help="清单路径")
    parser.add_argument("--resolved", type=Path, default=DEFAULT_RESOLVED, help="Package.resolved 路径")
    parser.add_argument("--notices", type=Path, default=DEFAULT_NOTICES, help="生成物路径")
    parser.add_argument("--checkouts", type=Path, default=DEFAULT_CHECKOUTS, help="SPM checkouts 目录")
    args = parser.parse_args(argv)

    try:
        if args.selftest:
            return selftest()
        if args.emit:
            return emit(args.json, args.notices)
        return check(args.json, args.resolved, args.checkouts, args.notices)
    except ManifestError as exc:
        print(f"[third-party-licenses] FAIL 清单错误：{exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
