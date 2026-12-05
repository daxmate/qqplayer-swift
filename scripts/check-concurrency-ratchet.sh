#!/usr/bin/env bash
#
# check-concurrency-ratchet.sh — Mac 编译面并发注解棘轮
#                              （@preconcurrency / @unchecked Sendable / nonisolated(unsafe)）
#
# 为什么存在（Q8）：2026-12-05 Mac target 迁 Swift 6 时，真正挡住编译的 error 只有 7 处，
# 其余全靠 92 处 @unchecked Sendable（61 文件）、35 处 @preconcurrency import GRDB、
# 26 处 nonisolated(unsafe)（10 文件）让编译器闭嘴。这些注解里既有「有锁真安全」，
# 也有「没锁假安全」（如 StateManager 无锁读写 JSON）。数字一旦反弹，迁移成果会被
# 悄悄吃掉，且 review 时肉眼看不出来 —— 所以做成「只降不升」的棘轮。
#
# 口径（不靠目录猜、不靠人工名单）：
#   - 编译面 = TingFi.xcodeproj 里 TingFiMac target 的
#     PBXFileSystemSynchronizedBuildFileExceptionSet.membershipExceptions（.swift）。
#     这就是 Xcode 实际交给 Mac target 的文件名单；iOS 独有文件不会误算进来。
#   - 计数 = 文件文本里的正则命中次数。基线双层冻结「总数」+「文件级次数」：
#       总数 > 基线                         → 红（整体反弹）
#       单文件次数 > 基线                   → 红（单文件反弹）
#       基线里没有的文件出现任意命中        → 红（新增豁免点必须先降掉旧的再提交）
#       次数下降 / 文件清零或消失           → 绿（允许；鼓励继续降）
#   - 基线只能通过 --emit 打印后「手工收紧替换」，脚本不会自动回写。
#
# 用法：
#   scripts/check-concurrency-ratchet.sh              # 校验（CI / preflight 用）
#   scripts/check-concurrency-ratchet.sh --selftest   # 合成数据正反自证（四条规则各自变红/变绿）
#   scripts/check-concurrency-ratchet.sh --emit       # 打印当前实测基线（只允许收紧后手工替换）
#
# 退出码：0 = 通过（含下降）；1 = 棘轮被突破 / 自证失败；2 = 环境或用法错误
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
exec python3 - "$REPO_ROOT" "$@" <<'PYEOF'
import json
import os
import re
import shutil
import sys
import tempfile

ROOT = sys.argv[1]
ARGS = sys.argv[2:]

TARGET = "TingFiMac"
SOURCE_FOLDER = "TingFi"

# (基线 key, 展示名, 正则)
CATEGORIES = [
    ("preconcurrency", "@preconcurrency", re.compile(r"@preconcurrency\b")),
    ("unchecked_sendable", "@unchecked Sendable", re.compile(r"@unchecked\s+Sendable\b")),
    ("nonisolated_unsafe", "nonisolated(unsafe)", re.compile(r"nonisolated\(unsafe\)")),
]


def die_env(message):
    sys.stderr.write("❌ " + message + "\n")
    sys.exit(2)


def read_text(path):
    with open(path, encoding="utf-8", errors="replace") as handle:
        return handle.read()


def write_text(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)


def object_chunks(pbx):
    """把 pbxproj 的 objects 段拆成 (id, 注释名, 块体)。

    逐行解析，依赖 Xcode 的标准缩进格式：
        头部  "TAB TAB <24位ID> /* 名字 */ = {"
        结束  "TAB TAB };"
    行数/结构不符时对象数会明显偏少，parse_surface 会显式报错而不是静默算 0。
    """
    lines = pbx.split("\n")
    header = re.compile(r"^\t\t([0-9A-Fa-f]{24}) /\* (.*) \*/ = \{$")
    chunks = []
    index = 0
    while index < len(lines):
        match = header.match(lines[index])
        if not match:
            index += 1
            continue
        end = index + 1
        while end < len(lines) and lines[end] != "\t\t};":
            end += 1
        if end >= len(lines):
            break
        chunks.append((match.group(1), match.group(2), "\n".join(lines[index + 1:end])))
        index = end + 1
    return chunks


def parse_surface(root):
    """返回 TingFiMac target 的 .swift 编译面（相对 TingFi/ 的路径，已排序）。"""
    pbx_path = os.path.join(root, "TingFi.xcodeproj", "project.pbxproj")
    if not os.path.isfile(pbx_path):
        die_env("找不到 %s —— 本脚本必须在仓库根（含 TingFi.xcodeproj）运行" % pbx_path)
    pbx = read_text(pbx_path)

    target_ids = re.findall(
        r"([0-9A-Fa-f]{24}) /\* " + re.escape(TARGET) + r" \*/ = \{\s*\n\s*isa = PBXNativeTarget;",
        pbx,
    )
    if not target_ids:
        die_env("pbxproj 里找不到 %s target（PBXNativeTarget 块）" % TARGET)
    target_id = target_ids[0]

    chunks = object_chunks(pbx)
    if not chunks:
        die_env("pbxproj 对象解析结果为空 —— 文件格式已变（缩进/结构），请更新本脚本解析器")

    exception_name = 'Exceptions for "%s" folder in "%s" target' % (SOURCE_FOLDER, TARGET)
    membership = []
    found_set = False
    for _, name, body in chunks:
        if name != exception_name:
            continue
        if not re.search(r"\btarget = " + target_id + r"\b", body):
            continue
        if "PBXFileSystemSynchronizedBuildFileExceptionSet" not in body:
            continue
        match = re.search(r"membershipExceptions = \((.*?)\);", body, re.S)
        if not match:
            continue
        found_set = True
        entries = [item.strip().strip('"') for item in match.group(1).split(",")]
        membership.extend(entry for entry in entries if entry)

    if not found_set:
        die_env(
            "找不到 %s 的 PBXFileSystemSynchronizedBuildFileExceptionSet.membershipExceptions"
            % TARGET
        )

    swift_files = sorted({entry for entry in membership if entry.endswith(".swift")})
    if not swift_files:
        die_env("%s 编译面的 .swift 名单为空 —— pbxproj 结构可能已变" % TARGET)
    return swift_files


def scan(root):
    """返回 (编译面文件数, {category: {file: count}})。"""
    rels = parse_surface(root)
    counts = {key: {} for key, _, _ in CATEGORIES}
    for rel in rels:
        path = os.path.join(root, SOURCE_FOLDER, rel)
        if not os.path.isfile(path):
            die_env("pbxproj 编译面里的文件不存在：%s（工程成员与磁盘不一致）" % rel)
        text = read_text(path)
        for key, _, pattern in CATEGORIES:
            hits = len(pattern.findall(text))
            if hits:
                counts[key][rel] = hits
    return len(rels), counts


def load_baseline(root):
    path = os.path.join(root, "scripts", "concurrency-baseline.json")
    if not os.path.isfile(path):
        die_env("找不到基线 %s（用 --emit 生成后手工替换）" % path)
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def compare(counts, baseline):
    """返回 (problems, notes)。problems 非空 = 棘轮被突破。"""
    problems = []
    notes = []
    limits = baseline.get("limits") or {}
    base_files = baseline.get("files") or {}
    for key, label, _ in CATEGORIES:
        limit = limits.get(key)
        if not isinstance(limit, int):
            die_env("基线缺少 limits.%s（整数）" % key)
        current = counts.get(key, {})
        current_total = sum(current.values())
        base_map = base_files.get(key) or {}
        base_total = sum(base_map.values())
        if base_total != limit:
            die_env(
                "基线自相矛盾：limits.%s = %d，但 files.%s 合计 %d"
                % (key, limit, key, base_total)
            )

        if current_total > limit:
            problems.append(
                "%s 总数 %d > 基线 %d（+%d）" % (label, current_total, limit, current_total - limit)
            )
        for name in sorted(current):
            hits = current[name]
            allowed = base_map.get(name, 0)
            if allowed == 0:
                problems.append("%s 新增豁免点：%s（%d 处；基线里没有这个文件）" % (label, name, hits))
            elif hits > allowed:
                problems.append("%s 单文件反弹：%s %d > 基线 %d" % (label, name, hits, allowed))

        if current_total < limit:
            notes.append("%s %d < 基线 %d（可收紧）" % (label, current_total, limit))
        for name in sorted(base_map):
            if name not in current:
                notes.append("%s 已清零：%s（%d → 0）" % (label, name, base_map[name]))
    return problems, notes


def print_summary(surface_count, counts, baseline):
    print("Mac 编译面：%d 个 .swift（target %s）" % (surface_count, TARGET))
    limits = baseline.get("limits") or {}
    for key, label, _ in CATEGORIES:
        current = counts.get(key, {})
        print(
            "  %-22s %3d / 基线 %3d   （%d 个文件）"
            % (label, sum(current.values()), limits.get(key, -1), len(current))
        )


def run_check(root):
    surface_count, counts = scan(root)
    baseline = load_baseline(root)
    print_summary(surface_count, counts, baseline)
    problems, notes = compare(counts, baseline)
    for note in notes:
        print("  ⬇️  " + note)
    if problems:
        print("")
        print("❌ 并发注解棘轮被突破（只降不升）:")
        for problem in problems:
            print("  ❌ " + problem)
        print("修复：去掉新增/反弹的注解（换成等价隔离手段），不要调高基线。")
        return 1
    print("✅ 并发注解棘轮通过")
    return 0


def emit(root):
    surface_count, counts = scan(root)
    baseline = {
        "version": 1,
        "note": "Mac 编译面并发注解上限（只降不升）。用 scripts/check-concurrency-ratchet.sh --emit 打印，收紧后手工替换，禁止脚本自动回写。",
        "target": TARGET,
        "swift_files_at_baseline": surface_count,
        "limits": {key: sum(counts[key].values()) for key, _, _ in CATEGORIES},
        "files": {
            key: {name: counts[key][name] for name in sorted(counts[key])}
            for key, _, _ in CATEGORIES
        },
    }
    print(json.dumps(baseline, ensure_ascii=False, indent=2))
    return 0


# ---------------------------------------------------------------- selftest

FAKE_TARGET_ID = "A0A0A0A0A0A0A0A0A0A0A0A0"
FAKE_SET_ID = "B0B0B0B0B0B0B0B0B0B0B0B0"


def make_fake_repo(members, files, baseline):
    """合成一个最小仓库：pbxproj 成员名单 + 源文件 + 基线。"""
    tmp = tempfile.mkdtemp(prefix="q8-ratchet-selftest-")
    member_lines = "".join("\t\t\t\t%s,\n" % member for member in members)
    pbx = (
        "// !$*UTF8*$!\n"
        "{\n"
        "\tarchiveVersion = 1;\n"
        "\tobjects = {\n"
        "\t\t%s /* TingFiMac */ = {\n"
        "\t\t\tisa = PBXNativeTarget;\n"
        "\t\t\tname = TingFiMac;\n"
        "\t\t};\n"
        "\t\t%s /* Exceptions for \"TingFi\" folder in \"TingFiMac\" target */ = {\n"
        "\t\t\tisa = PBXFileSystemSynchronizedBuildFileExceptionSet;\n"
        "\t\t\tmembershipExceptions = (\n"
        "%s"
        "\t\t\t);\n"
        "\t\t\ttarget = %s;\n"
        "\t\t};\n"
        "\t};\n"
        "}\n"
    ) % (FAKE_TARGET_ID, FAKE_SET_ID, member_lines, FAKE_TARGET_ID)
    write_text(os.path.join(tmp, "TingFi.xcodeproj", "project.pbxproj"), pbx)
    for rel, text in files.items():
        write_text(os.path.join(tmp, SOURCE_FOLDER, rel), text)
    write_text(
        os.path.join(tmp, "scripts", "concurrency-baseline.json"),
        json.dumps(baseline, ensure_ascii=False, indent=2),
    )
    return tmp


def selftest_case(index, name, members, files, baseline, expect_failure, needle=None):
    tmp = make_fake_repo(members, files, baseline)
    try:
        surface_count, counts = scan(tmp)
        problems, _ = compare(counts, baseline)
        failed = bool(problems)
        if failed != expect_failure:
            print(
                "❌ selftest %d/4 %s：期望%s，实际%s"
                % (index, name, "变红" if expect_failure else "变绿", "变红" if failed else "变绿")
            )
            for problem in problems:
                print("      " + problem)
            return False
        if needle and not any(needle in problem for problem in problems):
            print("❌ selftest %d/4 %s：变红了，但报错没命中 %r" % (index, name, needle))
            for problem in problems:
                print("      " + problem)
            return False
        detail = problems[0] if problems else "无告警"
        print("✅ selftest %d/4 %s → %s（%s）" % (index, "变红" if failed else "变绿", name, detail))
        return True
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def selftest():
    base_files = {
        "A.swift": "@preconcurrency import GRDB\nfinal class A: @unchecked Sendable {}\n",
        "B.swift": "nonisolated(unsafe) var counter = 0\n",
    }
    members = ["A.swift", "B.swift"]

    def baseline(preconcurrency_limit=1, a_preconcurrency=1):
        return {
            "version": 1,
            "target": TARGET,
            "limits": {
                "preconcurrency": preconcurrency_limit,
                "unchecked_sendable": 1,
                "nonisolated_unsafe": 1,
            },
            "files": {
                "preconcurrency": {"A.swift": a_preconcurrency},
                "unchecked_sendable": {"A.swift": 1},
                "nonisolated_unsafe": {"B.swift": 1},
            },
        }

    results = []
    # 1) 与基线一致 → 绿（基线自身可用）
    results.append(
        selftest_case(1, "基线一致", members, base_files, baseline(), expect_failure=False)
    )
    # 2) 数字增加 → 红
    more = dict(base_files)
    more["A.swift"] = base_files["A.swift"] + "@preconcurrency import Foo\n"
    results.append(
        selftest_case(2, "注解增加", members, more, baseline(), expect_failure=True, needle="总数")
    )
    # 3) 数字减少 → 绿（棘轮只拦上升）
    fewer = dict(base_files)
    fewer["A.swift"] = "final class A: @unchecked Sendable {}\n"
    results.append(
        selftest_case(
            3,
            "注解减少",
            members,
            fewer,
            baseline(a_preconcurrency=2, preconcurrency_limit=2),
            expect_failure=False,
        )
    )
    # 4) 文件名单变化（新文件带豁免点）→ 红
    added = dict(base_files)
    added["C.swift"] = "struct C: @unchecked Sendable {}\n"
    results.append(
        selftest_case(
            4,
            "新增文件带豁免点",
            members + ["C.swift"],
            added,
            baseline(),
            expect_failure=True,
            needle="C.swift",
        )
    )

    if all(results):
        print("✅ selftest 全部通过（4/4：增加红 / 减少绿 / 新文件红 / 基线一致绿）")
        return 0
    print("❌ selftest 未通过")
    return 1


def main():
    if ARGS == ["--selftest"]:
        return selftest()
    if ARGS == ["--emit"]:
        return emit(ROOT)
    if ARGS in ([], ["--check"]):
        return run_check(ROOT)
    if ARGS == ["-h"] or ARGS == ["--help"]:
        print("用法：check-concurrency-ratchet.sh [--selftest | --emit | --check]")
        return 0
    sys.stderr.write("❌ 未知参数：%s（可用：--selftest、--emit、--check、--help）\n" % " ".join(ARGS))
    return 2


if __name__ == "__main__":
    sys.exit(main())
PYEOF
