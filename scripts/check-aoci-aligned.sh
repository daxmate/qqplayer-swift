#!/usr/bin/env bash
#
# check-aoci-aligned.sh — AOCI 覆盖度门禁（2026-12-02 立，用户拍板）
#
# 与 check-aoci-abs-paths.sh 分工：那个查「结构位」（段根 / R 引用格式），
# 本脚本查「覆盖度」——索引条目是否还对齐当前代码（stale / missing / orphan）。
#
# 背景：aoci maintain 本身是增量的（只签发变更过的文件），但提交时没人被要求
# 跑它，漂移就一路攒（2026-12-02 补了 49 条 stale+missing）。本门禁把「对齐」
# 变成合入 main 的硬条件。
#
# 修法：aoci verify 看清单 → MCP aoci_maintain 领增量候选写条目 →
#       aoci_update_entry 提交 → 索引改动随本次提交一起推。
#       不要用 cognition_optimization 复核队列代替（那是全量复核，与提交无关）。
#
# 自证：AOCI_VERIFY_JSON_FILE=<json> 注入 verify 输出，可离线测红/绿两支。
#      AOCI_BIN=<path> 指定 aoci 可执行文件（默认 PATH，再退回 ~/.local/bin/aoci）。
#
# 退出码：0 = 已对齐（或无 aoci.txt）；1 = 未对齐 / 环境缺失；2 = 用法错误

set -euo pipefail

REPO="$PWD"
if [ "${1:-}" = "--repo" ] && [ -n "${2:-}" ]; then
  REPO="$2"
fi

cd "$REPO"

if [ ! -f aoci.txt ]; then
  echo "AOCI: 无 aoci.txt，跳过覆盖度门禁"
  exit 0
fi

JSON=""
if [ -n "${AOCI_VERIFY_JSON_FILE:-}" ]; then
  JSON="$(cat "$AOCI_VERIFY_JSON_FILE")"
else
  AOCI_BIN="${AOCI_BIN:-}"
  if [ -z "$AOCI_BIN" ]; then
    if command -v aoci >/dev/null 2>&1; then
      AOCI_BIN="$(command -v aoci)"
    elif [ -x "$HOME/.local/bin/aoci" ]; then
      AOCI_BIN="$HOME/.local/bin/aoci"
    else
      echo "❌ AOCI: 找不到 aoci 可执行文件（PATH 与 ~/.local/bin 都没有）。"
      echo "   本机未装 aoci 时无法校验索引覆盖度；装上后重跑，或 AOCI_GATE_SKIP=1 只在确知已对齐时临时跳过。"
      [ "${AOCI_GATE_SKIP:-}" = "1" ] && { echo "   已按 AOCI_GATE_SKIP=1 跳过。"; exit 0; }
      exit 1
    fi
  fi
  # 未对齐时 verify 自身以非 0 退出，这里只关心 JSON
  JSON="$("$AOCI_BIN" verify --json 2>/dev/null || true)"
fi

if [ -z "$JSON" ]; then
  echo "❌ AOCI: aoci verify 没有输出，无法判定对齐状态。"
  exit 1
fi

VERDICT="$(AOCI_JSON="$JSON" python3 -c '
import json, os
d = json.loads(os.environ["AOCI_JSON"])
aligned = d.get("governance_aligned")
if aligned is None:
    aligned = (d.get("governance") or {}).get("governance_aligned")
print("true" if aligned is True else "false")
')"

if [ "$VERDICT" = "true" ]; then
  echo "✅ AOCI 索引已对齐"
  exit 0
fi

echo "❌ AOCI 索引未对齐 —— 代码改了但条目没跟上（stale / missing / orphan 之一）。"
echo "   修法：aoci verify 看清单 → MCP aoci_maintain 领增量候选 → aoci_update_entry 提交 → 索引随本次提交一起推。"
AOCI_JSON="$JSON" python3 -c '
import json, os
d = json.loads(os.environ["AOCI_JSON"])
g = d.get("governance") or {}
drift = g.get("code_drift") or {}
lines = []
for key in ("missing", "orphan", "stale", "unbaselined"):
    val = drift.get(key) or g.get(key)
    if isinstance(val, list) and val:
        lines.append("%s(%d): %s" % (key, len(val), ", ".join(map(str, val[:10]))))
    elif isinstance(val, int) and val:
        lines.append("%s: %d" % (key, val))
print("\n".join(lines) if lines else "（治理结果：%s / 下一步：%s）" % (g.get("result"), g.get("next_required_action")))
' || true
exit 1
