#!/usr/bin/env python3
"""SPM 共享缓存路径自愈 —— 只改 workspace-state.json 里的 artifacts 绝对路径。

为什么存在（2026-12-05 事故）：
    仓库目录从 ~/codes/qqplayer-swift 改名成 ~/codes/tingfi 后，共享缓存
    <cache>/workspace-state.json 里仍然记录着 10 处旧绝对路径：
        "path" : "<旧根>/artifacts/<pkg>/<name>/<name>.xcframework"
    xcodebuild 于是直接报
        error: There is no XCFramework found at '<旧根>/artifacts/...'
    整包构建失败，而 artifacts 实体其实就在新 cache 目录下。

行为（唯一自愈入口，供 scripts/xcbuild.sh 调用）：
    1. 没有 workspace-state.json → 打印后退出 0（不是错误）。
    2. JSON 解析失败 → 打印原因、退出 2，文件一字不动。
    3. 收集所有「绝对路径且含 /artifacts/」的字符串：
         - 路径存在 → 跳过；
         - 不存在 → 取 /artifacts/ 之后的后缀，若 <cache>/artifacts/<后缀> 存在
           → 记为待改写；否则跳过（不瞎改）。
    4. 无待改 → 打印「无需自愈」（--quiet 时静默），退出 0，不写盘、不备份。
    5. 有待改 → 备份到 ${TMPDIR:-/tmp}/workspace-state.json.bak.<UTC 时间戳>（600），
       文本级精确替换后写同目录临时文件 + os.replace 原子替换；替换后再 json.load
       校验，失败则恢复备份并退出 2。
    6. --dry-run 只列出将改写的路径，绝不写盘。

用法：
    python3 scripts/spm-state-heal.py <cache_dir> [--dry-run] [--quiet]
"""

import argparse
import datetime
import json
import os
import sys
import tempfile

ARTIFACTS_MARK = "/artifacts/"


def log(msg, quiet=False):
    if not quiet:
        print(msg)


def collect_path_strings(node):
    """递归收集 JSON 里所有字符串值（保持出现顺序）。"""
    if isinstance(node, str):
        yield node
    elif isinstance(node, dict):
        for value in node.values():
            yield from collect_path_strings(value)
    elif isinstance(node, list):
        for value in node:
            yield from collect_path_strings(value)


def artifact_paths(document):
    """所有「绝对路径 + 含 /artifacts/」的字符串，去重保序。"""
    seen = {}
    for value in collect_path_strings(document):
        if not value.startswith("/") or ARTIFACTS_MARK not in value:
            continue
        seen.setdefault(value, None)
    return list(seen)


def plan_rewrites(paths, cache_dir):
    """返回 (待改写 [(旧, 新)], 跳过数)。"""
    plan = []
    skipped = 0
    artifacts_root = os.path.join(cache_dir, "artifacts")
    for old in paths:
        if os.path.exists(old):
            continue
        suffix = old.split(ARTIFACTS_MARK, 1)[1]
        candidate = os.path.join(artifacts_root, suffix)
        if candidate != old and os.path.exists(candidate):
            plan.append((old, candidate))
        else:
            skipped += 1
    return plan, skipped


def json_escape(text):
    """与磁盘上 JSON 字符串字面量一致的转义形式。"""
    return json.dumps(text, ensure_ascii=False)[1:-1]


def backup_path():
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%S")
    return os.path.join(os.environ.get("TMPDIR") or "/tmp", "workspace-state.json.bak." + stamp)


def write_backup(state_path, raw):
    target = backup_path()
    with open(target, "w", encoding="utf-8") as handle:
        handle.write(raw)
    os.chmod(target, 0o600)
    return target


def fail(message):
    print("❌ " + message, file=sys.stderr)
    return 2


def main(argv):
    parser = argparse.ArgumentParser(
        description="修复 SPM 共享缓存 workspace-state.json 里的旧 artifacts 绝对路径",
    )
    parser.add_argument("cache_dir", help="共享 SPM 缓存目录（含 workspace-state.json）")
    parser.add_argument("--dry-run", action="store_true", help="只打印将改写的路径，不写盘")
    parser.add_argument("--quiet", action="store_true", help="无事可做时不输出")
    args = parser.parse_args(argv)

    cache_dir = args.cache_dir
    state_path = os.path.join(cache_dir, "workspace-state.json")

    if not os.path.isfile(state_path):
        log("ℹ️  没有 workspace-state.json，跳过自愈：" + state_path, args.quiet)
        return 0

    try:
        with open(state_path, "r", encoding="utf-8") as handle:
            raw = handle.read()
        document = json.loads(raw)
    except (OSError, ValueError) as error:
        return fail("workspace-state.json 解析失败，未做任何改动：%s" % error)

    plan, _skipped = plan_rewrites(artifact_paths(document), cache_dir)
    if not plan:
        log("✔ 无需自愈：" + state_path, args.quiet)
        return 0

    if args.dry_run:
        print("ℹ️  dry-run：将自愈 %d 处（未写入）" % len(plan))
        for old, new in plan:
            print("   %s → %s" % (old, new))
        return 0

    # 文本级精确替换：只换这些路径字符串，其余格式（缩进、键序、转义）字节不变。
    new_raw = raw
    replaced = 0
    for old, new in plan:
        old_literal = json_escape(old)
        new_literal = json_escape(new)
        hits = new_raw.count(old_literal)
        if hits == 0:
            return fail("在文件文本里找不到待改写路径，未做任何改动：" + old)
        new_raw = new_raw.replace(old_literal, new_literal)
        replaced += hits

    try:
        healed = json.loads(new_raw)
    except ValueError as error:
        return fail("改写后 JSON 不合法，未做任何改动：%s" % error)

    remaining = [old for old in artifact_paths(healed) if old in {p[0] for p in plan}]
    if remaining:
        return fail("改写后仍残留旧路径，未做任何改动：" + remaining[0])

    try:
        backup = write_backup(state_path, raw)
    except OSError as error:
        return fail("备份失败，未做任何改动：%s" % error)

    directory = os.path.dirname(os.path.abspath(state_path))
    temp_path = None
    try:
        mode = os.stat(state_path).st_mode & 0o777
        fd, temp_path = tempfile.mkstemp(prefix=".workspace-state.json.", suffix=".tmp", dir=directory)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(new_raw)
        os.chmod(temp_path, mode)
        os.replace(temp_path, state_path)
        temp_path = None
        with open(state_path, "r", encoding="utf-8") as handle:
            json.load(handle)
    except (OSError, ValueError) as error:
        if temp_path and os.path.exists(temp_path):
            os.unlink(temp_path)
        try:
            with open(state_path, "w", encoding="utf-8") as handle:
                handle.write(raw)
        except OSError:
            pass
        return fail("写入/校验失败，已恢复备份原文：%s" % error)

    for old, new in plan:
        print("   %s → %s" % (old, new))
    print("✔ SPM 缓存路径自愈：%d 处（备份 %s）" % (len(plan), backup))
    if replaced != len(plan):
        print("ℹ️  文本命中 %d 处（含同路径重复出现）" % replaced)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
