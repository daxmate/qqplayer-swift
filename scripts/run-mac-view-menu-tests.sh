#!/usr/bin/env bash
# 已由 TingFiMacTests 覆盖（scripts/xcbuild.sh test -scheme TingFiMacTests），待用户批准后删除。
# run-mac-view-menu-tests.sh — MacViewMenuState 的 swiftc 断言（无模拟器、无 DerivedData）
#
# 为什么存在：仓库没有 macOS 单测 target（TingFiTests 的 SDKROOT=iphoneos，
# 见 docs/sync-invariants.md:171），`TingFi/Mac/*` 不编 iOS；而「显示」菜单的侧栏三态
# 与播放条显隐持久化都是纯逻辑 + UserDefaults 行为，编译级验证抓不到。
# 沿用 `run-mac-column-width-tests.sh` / `run-mac-window-chrome-tests.sh` 的做法：
# swiftc **直编生产源码**（不复制实现）+ scripts/mac-view-menu-harness 夹具；
# CI 由 macOS 通道执行本脚本。
#
# 用法：
#   bash scripts/run-mac-view-menu-tests.sh          # 跑断言
#   VERBOSE=1 bash scripts/run-mac-view-menu-tests.sh
#
# 环境变量：OUT_DIR（默认 /tmp/tingfi-mac-view-menu-harness）

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1

OUT_DIR="${OUT_DIR:-/tmp/tingfi-mac-view-menu-harness}"
mkdir -p "$OUT_DIR"
VERBOSE="${VERBOSE:-0}"

PROD_SOURCES=(
  "TingFi/Mac/MacViewMenuState.swift"
)

FIXTURE_SOURCES=(
  "scripts/mac-view-menu-harness/main.swift"
)

echo "▶︎ 编译 harness（生产源码 + 夹具）"
swiftc -swift-version 5 -Onone -o "$OUT_DIR/mac-view-menu-harness" \
  "${PROD_SOURCES[@]}" "${FIXTURE_SOURCES[@]}" 2>&1 | tee "$OUT_DIR/compile.log"
compile_status="${PIPESTATUS[0]}"
if [ "$compile_status" -ne 0 ]; then
  echo "❌ harness 编译失败（详见 $OUT_DIR/compile.log）"
  exit 1
fi
[ "$VERBOSE" -eq 1 ] && echo "✅ harness 编译通过 → $OUT_DIR/mac-view-menu-harness"

echo "▶︎ 运行断言"
"$OUT_DIR/mac-view-menu-harness"
exit $?
