#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH

IND="$HOME/dev/cedryu-independent"
OVL="$IND/overlay"
BR="$IND/buildroot"
EXT="$IND/br2-external"
REL="$IND/releases/v0.2.0-niri-aura"

# 1. 永久取消 overlay 的 prefer-no-csd
NIRI_CFG="$OVL/etc/xdg/niri/config.kdl"
if [ -f "$NIRI_CFG" ]; then
  sed -i 's|^[[:space:]]*prefer-no-csd|// prefer-no-csd|' "$NIRI_CFG"
  grep -n 'prefer-no-csd' "$NIRI_CFG" || true
else
  echo "ERROR: 找不到 $NIRI_CFG，請先確認已執行 setup-niri-compositor.sh"
  exit 1
fi

# 2. 永久啟用 foot.ini [csd] 標題列與紅黃綠按鈕
FOOT_CFG="$OVL/etc/xdg/foot/foot.ini"
mkdir -p "$(dirname "$FOOT_CFG")"
if [ -f "$FOOT_CFG" ]; then
  awk '
    /^\[csd\]/ { skip=1; next }
    /^\[/      { skip=0 }
    !skip      { print }
  ' "$FOOT_CFG" > "${FOOT_CFG}.tmp"
  mv "${FOOT_CFG}.tmp" "$FOOT_CFG"
fi

cat >> "$FOOT_CFG" <<'EOF'

[csd]
preferred=client
size=30
border-width=1
color=e6141b29
border-color=ff3b4e6e
button-color=ffeef2f9
button-minimize-color=fffebc2e
button-maximize-color=ff28c840
button-close-color=ffff5f57
EOF

# 3. 確認 cedryu-session 預設合成器維持為 niri（無 3D 加速時仍自動降級 labwc 防黑畫面）
SESSION_SH="$OVL/usr/bin/cedryu-session"
if [ -f "$SESSION_SH" ]; then
  sed -i 's|WANT_WM="\${CEDRYU_WM:-[^}]*}"|WANT_WM="${CEDRYU_WM:-niri}"|' "$SESSION_SH"
  grep -n 'WANT_WM=' "$SESSION_SH"
fi

# 4. 快速重打包 rootfs.erofs 並更新 v0.2.0-niri-aura 快照
cd "$BR"
make BR2_EXTERNAL="$EXT"
FSCK_EROFS="$(command -v fsck.erofs || find "$BR/output/host" -maxdepth 2 -name fsck.erofs -type f 2>/dev/null | head -n1 || true)"
if [ -n "$FSCK_EROFS" ]; then
  "$FSCK_EROFS" "$BR/output/images/rootfs.erofs" && echo "CEDRYU NIRI MODERN CSD OK"
else
  echo "NOTE: fsck.erofs not found; skipping check (image build already completed)"
fi
mkdir -p "$REL"
cp -f "$BR/output/images/rootfs.erofs" "$REL/"
