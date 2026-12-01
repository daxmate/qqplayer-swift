#!/usr/bin/env bash
# 重复歌曲检测纯逻辑自检（无模拟器 · swiftc 直编生产源码）
#
# 覆盖：精确重复 / 疑似重复归一化 / 时长边界 / 并查集传递合并 /
#      可回收空间 / keeper 选择 / 排序 / 单曲组丢弃。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="${TMPDIR:-/tmp}/dup-detector-selftest"

swiftc -O -o "$BIN" \
    "$ROOT/TingFi/Services/DuplicateDetector.swift" \
    "$ROOT/scripts/dup-detector/selftest/main.swift"

exec "$BIN"
