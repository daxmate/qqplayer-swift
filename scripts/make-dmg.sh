#!/usr/bin/env bash
#
# make-dmg.sh — 生成带安装窗口布局的未签名 DMG（TingFi）
#
# 为什么存在：
#   以前 release 脚本里直接 `hdiutil create -srcfolder` 出包，没设置 Finder 窗口布局，
#   打开就是白底窗口、图标位置随机。本脚本负责「画窗口」：背景图 + 图标位置 + 固定视图，
#   把设置写进 .DS_Store，再压成只读 UDZO。签名 / 公证仍由 release 脚本负责。
#
# 用法：
#   scripts/make-dmg.sh --app <TingFi.app 路径> --version <2.4.1> --arch <arm64|x86_64> \
#                       --out <输出目录> [--background <png>]
#
# 产物：<out>/TingFi-<版本>-<arch>.dmg（未签名）
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

APP=""
VER=""
ARCH=""
OUT_DIR=""
BG_SRC=""

usage() {
  cat <<'USAGE'
用法：scripts/make-dmg.sh --app <TingFi.app 路径> --version <版本> --arch <arm64|x86_64> --out <输出目录> [--background <png>]

  --app         TingFi.app 路径（必需）
  --version     版本号，例如 2.4.1（必需，卷名用 "TingFi <版本>"）
  --arch        arm64 或 x86_64（必需，仅用于产物命名）
  --out         输出目录（必需，不存在会自动创建）
  --background  自定义背景图（1x 660×540 / 2x 1320×1080，默认优先引用 2x）；默认 assets/dmg/background.png。
                同名 @2x（<name>@2x.png）存在则一并拷入，但自定义背景仍按 1x 引用。
  -h, --help    显示本帮助

只产出未签名 DMG；签名 / 公证 / staple 由 release 脚本负责。
USAGE
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

log() {
  echo "==> $*"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      [[ $# -ge 2 ]] || die "--app 需要参数"
      APP="$2"; shift 2 ;;
    --version)
      [[ $# -ge 2 ]] || die "--version 需要参数"
      VER="$2"; shift 2 ;;
    --arch)
      [[ $# -ge 2 ]] || die "--arch 需要参数"
      ARCH="$2"; shift 2 ;;
    --out)
      [[ $# -ge 2 ]] || die "--out 需要参数"
      OUT_DIR="$2"; shift 2 ;;
    --background)
      [[ $# -ge 2 ]] || die "--background 需要参数"
      BG_SRC="$2"; shift 2 ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      die "未知参数：$1（--help 查看用法）" ;;
  esac
done

[[ -n "$APP" ]] || die "缺少 --app（--help 查看用法）"
[[ -n "$VER" ]] || die "缺少 --version（--help 查看用法）"
[[ -n "$ARCH" ]] || die "缺少 --arch（--help 查看用法）"
[[ -n "$OUT_DIR" ]] || die "缺少 --out（--help 查看用法）"
case "$ARCH" in
  arm64|x86_64) ;;
  *) die "--arch 只能是 arm64 或 x86_64，收到：$ARCH" ;;
esac
[[ -d "$APP" ]] || die "找不到 .app：$APP"
[[ -f "$APP/Contents/Info.plist" ]] || die "不是有效的 .app（缺 Contents/Info.plist）：$APP"

# 背景图：默认仓库 assets/dmg/，--background 可覆盖（为将来多语言留口）
# BG_REF_NAME = .DS_Store 实际引用的文件名：默认优先 2x（Finder 会把背景拉伸铺满窗口，
# 引用 1x 在 Retina 上会放大 2 倍导致文字发虚）；自定义背景一律回退 1x（见 below）。
BG_1X=""
BG_2X=""
BG_REF_NAME="background.png"
if [[ -n "$BG_SRC" ]]; then
  [[ -f "$BG_SRC" ]] || die "找不到背景图：$BG_SRC"
  BG_1X="$BG_SRC"
  if [[ "$BG_SRC" == *.png && -f "${BG_SRC%.png}@2x.png" ]]; then
    BG_2X="${BG_SRC%.png}@2x.png"
  fi
  log "自定义背景按 1x 引用：$BG_REF_NAME"
else
  BG_1X="$REPO_ROOT/assets/dmg/background.png"
  BG_2X="$REPO_ROOT/assets/dmg/background@2x.png"
  [[ -f "$BG_1X" ]] || die "找不到默认背景图：$BG_1X"
  if [[ -f "$BG_2X" ]]; then
    BG_REF_NAME="background@2x.png"
  else
    echo "WARN: 缺少 $BG_2X，回退引用 1x 背景（Retina 下可能发虚）" >&2
    BG_2X=""
  fi
fi

VOLNAME="TingFi $VER"
NAME="TingFi-$VER-$ARCH"
FINAL_DMG="$OUT_DIR/$NAME.dmg"
MOUNT_POINT="/Volumes/$VOLNAME"

mkdir -p "$OUT_DIR"

# 窗口内容区尺寸（px @1x）：必须与背景图一致，否则 Finder 会裁掉底部标签。
# bounds 640 是整窗高度，Finder 扣掉标题栏/状态栏后内容区约 540。
WINDOW_W=660
WINDOW_H=540

TMP_BASE="$(mktemp -d "/tmp/tingfi-dmg.${ARCH}.XXXXXX")"
STAGE="$TMP_BASE/stage"
TMP_DMG="$TMP_BASE/$NAME-rw.dmg"
APPLESCRIPT="$TMP_BASE/layout.applescript"
ATTACHED=0

cleanup() {
  set +e
  if [[ "$ATTACHED" == "1" ]]; then
    hdiutil detach "$MOUNT_POINT" -force -quiet >/dev/null 2>&1
  fi
  rm -rf "$TMP_BASE"
}
trap cleanup EXIT

# 1) 暂存目录
log "暂存 $APP → $STAGE"
mkdir -p "$STAGE/.background"
ditto "$APP" "$STAGE/TingFi.app"
ln -s /Applications "$STAGE/Applications"
cp "$BG_1X" "$STAGE/.background/background.png"
if [[ -n "$BG_2X" ]]; then
  cp "$BG_2X" "$STAGE/.background/background@2x.png"
else
  sips -z "$((WINDOW_H * 2))" "$((WINDOW_W * 2))" "$BG_1X" --out "$STAGE/.background/background@2x.png" >/dev/null
fi

# 2) 临时可写镜像
log "创建临时可写镜像"
hdiutil create -volname "$VOLNAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov -quiet "$TMP_DMG"

# 3) 挂载（残留挂载先摘掉）
if [[ -d "$MOUNT_POINT" ]]; then
  log "发现残留挂载 $MOUNT_POINT，先 detach"
  hdiutil detach "$MOUNT_POINT" -force -quiet || die "无法卸载残留挂载：$MOUNT_POINT"
fi

log "挂载 $TMP_DMG"
hdiutil attach "$TMP_DMG" -nobrowse -readwrite -noautoopen -quiet
ATTACHED=1

# 等挂载点真正就绪
for _ in $(seq 1 40); do
  [[ -d "$MOUNT_POINT" ]] && break
  sleep 0.25
done
[[ -d "$MOUNT_POINT" ]] || die "挂载点未出现：$MOUNT_POINT"

# -nobrowse 挂载的卷短时间不在 Finder 的 disk 列表里，直接 tell disk 会报 -1728；
# 先让 Finder 打开该卷，等它登记后再写布局。
open "$MOUNT_POINT" >/dev/null 2>&1 || true
sleep 1

# 4) Finder 窗口布局（失败必须报错，禁止静默产出白底包）
log "设置 Finder 窗口布局"
cat > "$APPLESCRIPT" <<APPLESCRIPT_EOF
with timeout of 60 seconds
  tell application "Finder"
    tell disk "$VOLNAME"
      open
      set current view of container window to icon view
      set toolbar visible of container window to false
      set statusbar visible of container window to false
      set the bounds of container window to {100, 100, 760, 640}
      set viewOptions to the icon view options of container window
      set arrangement of viewOptions to not arranged
      set icon size of viewOptions to 128
      set background picture of viewOptions to file ".background:$BG_REF_NAME"
      set shows icon preview of viewOptions to true
      set position of item "TingFi.app" of container window to {160, 240}
      set position of item "Applications" of container window to {500, 240}
      update without registering applications
      delay 1
      close container window
    end tell
  end tell
end timeout
APPLESCRIPT_EOF

LAYOUT_OK=0
for attempt in 1 2 3; do
  if osascript "$APPLESCRIPT" > "$TMP_BASE/osascript.log" 2>&1; then
    LAYOUT_OK=1
    break
  fi
  echo "布局第 ${attempt} 次失败，1 秒后重试" >&2
  sleep 1
done
if [[ "$LAYOUT_OK" != "1" ]]; then
  echo "--- osascript 输出 ---" >&2
  cat "$TMP_BASE/osascript.log" >&2
  die "Finder 窗口布局设置失败（见上）"
fi

# 给 Finder 一点时间把 .DS_Store 落盘，并确认窗口设置（bwsp）真的写进去了
sleep 2
if [[ ! -f "$MOUNT_POINT/.DS_Store" ]]; then
  die "Finder 未写入 .DS_Store，窗口布局未生效（拒绝产出白底包）"
fi
if ! grep -a -q "bwsp" "$MOUNT_POINT/.DS_Store"; then
  die ".DS_Store 缺窗口设置（bwsp），拒绝产出布局不可复现的包"
fi
if ! grep -a -q "$BG_REF_NAME" "$MOUNT_POINT/.DS_Store"; then
  die ".DS_Store 未记录背景图，拒绝产出白底包"
fi

# 布局完成后校验**被引用**背景图的高度：2x 期望 WINDOW_H*2，1x 期望 WINDOW_H，
# 防止再次出现底部标签被裁（Finder 会把背景拉伸铺满窗口内容区）
check_bg_height() {
  local file="$1" expect="$2" actual
  actual="$(sips -g pixelHeight "$file" 2>/dev/null | awk '/pixelHeight/ {print $2}')"
  [[ "$actual" == "$expect" ]] || die "背景图高度 ${actual:-读取失败} ≠ 窗口内容高度 $expect：$file"
}
if [[ "$BG_REF_NAME" == *@2x.png ]]; then
  check_bg_height "$MOUNT_POINT/.background/$BG_REF_NAME" "$((WINDOW_H * 2))"
else
  check_bg_height "$MOUNT_POINT/.background/$BG_REF_NAME" "$WINDOW_H"
fi

# 5) 卸载（重试 3 次，最后 force）
detach_volume() {
  local i
  for i in 1 2 3; do
    if hdiutil detach "$MOUNT_POINT" -quiet; then
      ATTACHED=0
      return 0
    fi
    echo "detach 失败，1 秒后重试（$i/3）" >&2
    sleep 1
  done
  echo "detach 重试仍失败，使用 -force" >&2
  if hdiutil detach "$MOUNT_POINT" -force -quiet; then
    ATTACHED=0
    return 0
  fi
  return 1
}

log "卸载 $MOUNT_POINT"
detach_volume || die "无法卸载 $MOUNT_POINT"

# 6) 压缩为只读 UDZO
log "压缩为 UDZO"
rm -f "$FINAL_DMG"
hdiutil convert "$TMP_DMG" -format UDZO -imagekey zlib-level=9 -o "$FINAL_DMG" -quiet

[[ -f "$FINAL_DMG" ]] || die "转换失败，未生成 $FINAL_DMG"

# 7) 输出结果（stage / 临时镜像由 trap 清理）
SIZE="$(du -h "$FINAL_DMG" | awk '{print $1}')"
echo "OK: $FINAL_DMG ($SIZE)"
