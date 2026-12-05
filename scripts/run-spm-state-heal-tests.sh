#!/usr/bin/env bash
# run-spm-state-heal-tests.sh — scripts/spm-state-heal.py 的行为断言（全部在 /tmp 桩目录）
#
# 为什么存在：workspace-state.json 是 SPM 的工作状态文件，改错会让整包构建直接失败。
# 自愈脚本必须做到「只改能改的、改前备份、改后校验、坏文件不动」，故用桩目录逐条验证。
#
# 用法：bash scripts/run-spm-state-heal-tests.sh
# 桩目录：mktemp -d /tmp/tingfi-spm-heal-tests.XXXXXX（跑完保留，便于排障）

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HEAL="${ROOT}/scripts/spm-state-heal.py"
REAL_REPO="/Users/dax/codes/tingfi"

# ---- 桩目录安全断言：非空、位于 /tmp（或 $TMPDIR）、不是真实仓库 ----
STUB="$(mktemp -d /tmp/tingfi-spm-heal-tests.XXXXXX)"
if [ -z "${STUB:-}" ]; then
  echo "❌ 桩目录为空，拒绝继续" >&2
  exit 1
fi
STUB_REAL="$(cd "${STUB}" && pwd -P)"
ALLOWED=0
case "${STUB_REAL}" in
  /tmp/*|/private/tmp/*) ALLOWED=1 ;;
esac
if [ "${ALLOWED}" -eq 0 ] && [ -n "${TMPDIR:-}" ]; then
  case "${STUB_REAL}" in
    "${TMPDIR%/}"/*) ALLOWED=1 ;;
  esac
fi
if [ "${ALLOWED}" -ne 1 ]; then
  echo "❌ 桩目录不在 /tmp 或 \$TMPDIR：${STUB_REAL}" >&2
  exit 1
fi
TOP="$(git -C "${STUB}" rev-parse --show-toplevel 2>/dev/null || true)"
if [ "${TOP}" = "${REAL_REPO}" ]; then
  echo "❌ 桩目录被 git 识别为真实仓库 ${REAL_REPO}，拒绝继续" >&2
  exit 1
fi

export TMPDIR="${STUB}/tmp"
mkdir -p "${TMPDIR}"

PASS=0
FAIL=0

pass_() {
  echo "PASS  $1"
  PASS=$((PASS + 1))
}

fail_() {
  echo "FAIL  $1"
  FAIL=$((FAIL + 1))
}

expect_eq() {
  local label="$1"
  local actual="$2"
  local expected="$3"
  if [ "${actual}" = "${expected}" ]; then
    pass_ "${label}"
  else
    fail_ "${label}（实际=<${actual}> 期望=<${expected}>）"
  fi
}

expect_contains() {
  local label="$1"
  local haystack="$2"
  local needle="$3"
  case "${haystack}" in
    *"${needle}"*) pass_ "${label}" ;;
    *) fail_ "${label}（输出里没有 <${needle}>）" ;;
  esac
}

sha_of() {
  shasum -a 256 "$1" | awk '{print $1}'
}

backup_count() {
  local n
  n="$(find "${TMPDIR}" -maxdepth 1 -name 'workspace-state.json.bak.*' 2>/dev/null | wc -l | tr -d ' ')"
  echo "${n:-0}"
}

clear_backups() {
  find "${TMPDIR}" -maxdepth 1 -name 'workspace-state.json.bak.*' -delete 2>/dev/null || true
}

# 生成 state：<state_path> <artifacts 相对后缀> <note>
write_state() {
  local state_path="$1"
  local suffix="$2"
  local note="$3"
  python3 - "${state_path}" "${suffix}" "${note}" <<'PY'
import json
import os
import sys

state_path, suffix, note = sys.argv[1], sys.argv[2], sys.argv[3]
document = {
    "object": {
        "artifacts": [
            {
                "kind": {"xcframework": {}},
                "packageRef": {"identity": "demo", "kind": "remoteSourceControl"},
                "path": suffix,
                "source": {"checksum": "abc", "type": "remote"},
                "targetName": "Demo",
            }
        ],
        "dependencies": [],
    },
    "version": 6,
    "note": note,
}
with open(state_path, "w", encoding="utf-8") as handle:
    json.dump(document, handle, indent=2, ensure_ascii=False)
    handle.write("\n")
PY
}

py_field() { # <state> <dotted.path>
  python3 - "$1" "$2" <<'PY'
import json
import sys

document = json.load(open(sys.argv[1], encoding="utf-8"))
node = document
for key in sys.argv[2].split("."):
    node = node[int(key)] if isinstance(node, list) else node[key]
print(node)
PY
}

py_valid() { # <state>
  python3 -c 'import json,sys; json.load(open(sys.argv[1], encoding="utf-8"))' "$1" >/dev/null 2>&1
}

echo "▶︎ 桩目录：${STUB}"
echo "▶︎ 自愈脚本：${HEAL}"

# ---- case 1：全有效（路径都在）→ 退出 0、文件字节不变、无备份 ----
CACHE1="${STUB}/case1/cache"
mkdir -p "${CACHE1}/artifacts/demo-binary/Demo/Demo.xcframework"
write_state "${CACHE1}/workspace-state.json" "${CACHE1}/artifacts/demo-binary/Demo/Demo.xcframework" "case1"
sha_before="$(sha_of "${CACHE1}/workspace-state.json")"
clear_backups
rc1=0
out1="$(python3 "${HEAL}" "${CACHE1}" 2>&1)" || rc1=$?
expect_eq "case1 退出码 0" "${rc1}" "0"
expect_eq "case1 文件 sha256 不变" "$(sha_of "${CACHE1}/workspace-state.json")" "${sha_before}"
expect_eq "case1 未产生备份" "$(backup_count)" "0"
expect_contains "case1 输出「无需自愈」" "${out1}" "无需自愈"

# ---- case 2：旧前缀（实体在新 cache）→ 改写 + 备份 + JSON 合法 + 其它字段不变 ----
CACHE2="${STUB}/case2/cache"
mkdir -p "${CACHE2}/artifacts/demo-binary/Demo/Demo.xcframework"
OLD2="/tmp/nonexistent-old-root/artifacts/demo-binary/Demo/Demo.xcframework"
NEW2="${CACHE2}/artifacts/demo-binary/Demo/Demo.xcframework"
write_state "${CACHE2}/workspace-state.json" "${OLD2}" "case2-note"
raw_before="$(cat "${CACHE2}/workspace-state.json")"
sha_before="$(sha_of "${CACHE2}/workspace-state.json")"
clear_backups
rc2=0
out2="$(python3 "${HEAL}" "${CACHE2}" 2>&1)" || rc2=$?
expect_eq "case2 退出码 0" "${rc2}" "0"
expect_eq "case2 文件已变更" "$([ "$(sha_of "${CACHE2}/workspace-state.json")" = "${sha_before}" ] && echo unchanged || echo changed)" "changed"
expect_eq "case2 path 改写到新 cache" "$(py_field "${CACHE2}/workspace-state.json" "object.artifacts.0.path")" "${NEW2}"
expect_eq "case2 其它字段（version）不变" "$(py_field "${CACHE2}/workspace-state.json" "version")" "6"
expect_eq "case2 其它字段（note）不变" "$(py_field "${CACHE2}/workspace-state.json" "note")" "case2-note"
if py_valid "${CACHE2}/workspace-state.json"; then pass_ "case2 改写后 JSON 合法"; else fail_ "case2 改写后 JSON 合法"; fi
BACKUP2="$(find "${TMPDIR}" -maxdepth 1 -name 'workspace-state.json.bak.*' 2>/dev/null | head -1)"
expect_eq "case2 备份存在" "$([ -n "${BACKUP2}" ] && echo yes || echo no)" "yes"
if [ -n "${BACKUP2}" ]; then
  expect_eq "case2 备份内容 == 原文" "$(cat "${BACKUP2}")" "${raw_before}"
  expect_eq "case2 备份权限 600" "$(stat -f %Lp "${BACKUP2}")" "600"
fi
expect_contains "case2 输出「自愈：1 处」" "${out2}" "自愈：1 处"

# ---- case 3：坏 JSON → 退出非 0、文件字节不变、无备份残留 ----
CACHE3="${STUB}/case3/cache"
mkdir -p "${CACHE3}/artifacts/demo-binary/Demo/Demo.xcframework"
printf '{ "object": { "artifacts": [ 
' > "${CACHE3}/workspace-state.json"
sha_before="$(sha_of "${CACHE3}/workspace-state.json")"
clear_backups
rc3=0
python3 "${HEAL}" "${CACHE3}" >/dev/null 2>&1 || rc3=$?
expect_eq "case3 退出码非 0" "$([ "${rc3}" -ne 0 ] && echo nonzero || echo zero)" "nonzero"
expect_eq "case3 文件 sha256 不变" "$(sha_of "${CACHE3}/workspace-state.json")" "${sha_before}"
expect_eq "case3 无备份残留" "$(backup_count)" "0"

# ---- case 4：path 不存在且新路径也不存在 → 退出 0、文件不变（不瞎改） ----
CACHE4="${STUB}/case4/cache"
mkdir -p "${CACHE4}/artifacts"
OLD4="/tmp/nonexistent-old-root/artifacts/ghost-pkg/Ghost/Ghost.xcframework"
write_state "${CACHE4}/workspace-state.json" "${OLD4}" "case4"
sha_before="$(sha_of "${CACHE4}/workspace-state.json")"
clear_backups
rc4=0
out4="$(python3 "${HEAL}" "${CACHE4}" 2>&1)" || rc4=$?
expect_eq "case4 退出码 0" "${rc4}" "0"
expect_eq "case4 文件 sha256 不变" "$(sha_of "${CACHE4}/workspace-state.json")" "${sha_before}"
expect_eq "case4 未产生备份" "$(backup_count)" "0"
expect_contains "case4 输出「无需自愈」" "${out4}" "无需自愈"

# ---- case 5：--dry-run（有待改）→ 退出 0、文件不变、无备份 ----
CACHE5="${STUB}/case5/cache"
mkdir -p "${CACHE5}/artifacts/demo-binary/Demo/Demo.xcframework"
OLD5="/tmp/nonexistent-old-root/artifacts/demo-binary/Demo/Demo.xcframework"
write_state "${CACHE5}/workspace-state.json" "${OLD5}" "case5"
sha_before="$(sha_of "${CACHE5}/workspace-state.json")"
clear_backups
rc5=0
out5="$(python3 "${HEAL}" "${CACHE5}" --dry-run 2>&1)" || rc5=$?
expect_eq "case5 退出码 0" "${rc5}" "0"
expect_eq "case5 dry-run 文件 sha256 不变" "$(sha_of "${CACHE5}/workspace-state.json")" "${sha_before}"
expect_eq "case5 dry-run 无备份" "$(backup_count)" "0"
expect_contains "case5 输出 dry-run 提示" "${out5}" "dry-run"

echo "----------"
echo "PASS=${PASS} FAIL=${FAIL}（桩目录 ${STUB}）"
if [ "${FAIL}" -ne 0 ]; then
  exit 1
fi
