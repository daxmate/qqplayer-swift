#!/usr/bin/env bash
#
# ci-ensure-local-source.sh — 自托管 runner 的 checkout 前置自检（2026-12-02 用户定）
#
# 背景：这台机器的 GitHub 大流量通道不稳（实测 shallow clone 12 MB 要 5 分钟，
# 而本地 file:// clone 0.53 秒）。于是 CI 工作区的 fetch 被重写指向本机检出
# （url.<file:///Users/dax/codes/tingfi>.insteadOf https://github.com/daxmate/tingfi）。
# 但本机检出可能落后于 GitHub（网页改过 / 另一台机器推过），那样 checkout 会失败。
#
# 本脚本在 actions/checkout 之前运行：
#   1) 本机检出存在 → 检查 CI 要构建的 commit 是否已在本地；
#   2) 不在 → 从 GitHub fetch 一次（只补缺的 commit，不动工作树）；
#   3) 仍不在 / 本机检出不存在 → 明确失败或放行走网络，由 checkout 决定。
#
# 用法：ci-ensure-local-source.sh <sha>
# 退出码：0 = 本地已有该 commit，或本机无检出（checkout 走网络即可）；
#         1 = 该 commit 在本地和 GitHub 都取不到（job 应当红）
#
# 环境变量：TINGFI_LOCAL_SOURCE 覆盖本机检出路径（测试用）

set -uo pipefail

SHA="${1:-}"
SRC="${TINGFI_LOCAL_SOURCE:-/Users/dax/codes/tingfi}"

if [ -z "$SHA" ]; then
  echo "usage: $0 <sha>" >&2
  exit 1
fi

# 托管 runner / 其他机器：没有本机检出，checkout 直接从 GitHub 拉，正常路径
if [ ! -d "$SRC/.git" ]; then
  echo "AOCI: 无本机检出（$SRC），checkout 走网络"
  exit 0
fi

if git -C "$SRC" cat-file -e "${SHA}^{commit}" 2>/dev/null; then
  echo "✅ 本机检出已有 $SHA，checkout 走 file:// 本地源"
  exit 0
fi

echo "⚠️  本机检出缺少 $SHA —— GitHub 与本地不同步，先从 GitHub 补一次"
# 并发 job 可能同时更新 origin/* → 偶发 ref 锁竞态；重试 3 次
fetch_ok=0
for attempt in 1 2 3; do
  if git -C "$SRC" fetch --no-tags --force origin "+refs/heads/*:refs/remotes/origin/*" 2>&1 | tail -5; then
    fetch_ok=1
    break
  fi
  echo "⚠️  fetch 尝试 $attempt 失败（可能是并发 ref 锁），重试…" >&2
  sleep 2
done
if [ "$fetch_ok" != "1" ]; then
  echo "❌ 从 GitHub fetch 失败（网络或权限），无法补齐 $SHA" >&2
  exit 1
fi

if git -C "$SRC" cat-file -e "${SHA}^{commit}" 2>/dev/null; then
  echo "✅ 已从 GitHub 补齐 $SHA，checkout 走 file:// 本地源"
  exit 0
fi

echo "❌ GitHub 上也没有 $SHA，无法构建" >&2
exit 1
