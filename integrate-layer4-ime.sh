#!/usr/bin/env bash
set -euo pipefail

ROOT="$HOME/dev/Cedryu-OS"
OVL="$ROOT/overlay"

mkdir -p \
  "$OVL/etc/cedryu" \
  "$OVL/etc/environment.d" \
  "$OVL/etc/systemd/user/graphical-session.target.wants" \
  "$OVL/etc/xdg/labwc" \
  "$OVL/etc/xdg/niri"

# 1. 建立 /etc/cedryu/cedryu.toml（供 cedryu-type-ctl 判定不可變環境，並作為 [ime] 宣告式預設值）
if [ ! -f "$OVL/etc/cedryu/cedryu.toml" ]; then
  cat > "$OVL/etc/cedryu/cedryu.toml" <<'TOML'
# Cedryu OS v0.1.0 — 單一宣告式系統設定（SSOT）
[system]
edition = "cedryu-os"
version = "0.1.0"
base = "almalinux-11"

[ime]
# 對應 ${XDG_CONFIG_HOME:-$HOME/.config}/fcitx5/conf/cedryu_type.conf（11 個持久化鍵）
language_mode = "Trilingual"       # Trilingual | Bilingual
vertical_candidate_list = true
auto_switch = true
autocomplete = true
typo_correction = true
smart_punctuation = true
smart_helpers = true
auto_spacing = false
quick_punctuation = true
page_size = 9                      # 5..=9
feedback_threshold = 2             # 1..=5
per_window_im_memory = true
TOML
  echo "CREATED $OVL/etc/cedryu/cedryu.toml"
else
  echo "SKIP    $OVL/etc/cedryu/cedryu.toml (already exists)"
fi

# 2. Wayland text-input-v3 環境變數：僅設 XMODIFIERS（給 XWayland），不強制覆寫 GTK_IM_MODULE / QT_IM_MODULE
cat > "$OVL/etc/environment.d/60-cedryu-ime.conf" <<'ENV'
# Cedryu OS Layer 4 — Fcitx 5 + cedryu-type (Wayland text-input-v3 優先)
# 刻意不強制設定 GTK_IM_MODULE / QT_IM_MODULE，讓 GTK4 與現代 Wayland App 原生走 text-input-v3
XMODIFIERS=@im=fcitx
ENV
echo "WROTE   $OVL/etc/environment.d/60-cedryu-ime.conf"

# 3. 首次登入 systemd --user 一次性初始化：自動啟用 cedryu-type（不覆蓋既有使用者 profile）
cat > "$OVL/etc/systemd/user/cedryu-ime-init.service" <<'UNIT'
[Unit]
Description=Cedryu OS First-Login IME Initialization (cedryu-type)
PartOf=graphical-session.target
Before=graphical-session.target
ConditionPathExists=/usr/bin/cedryu-type-ctl
ConditionPathExists=!%h/.config/fcitx5/profile

[Service]
Type=oneshot
ExecStart=/usr/bin/cedryu-type-ctl enable

[Install]
WantedBy=graphical-session.target
UNIT
ln -snf ../cedryu-ime-init.service \
  "$OVL/etc/systemd/user/graphical-session.target.wants/cedryu-ime-init.service"
echo "WROTE   $OVL/etc/systemd/user/cedryu-ime-init.service"

# 4. 整合 labwc environment 與 autostart（冪等更新）
if [ -f "$OVL/etc/xdg/labwc/environment" ]; then
  if ! grep -q '^XMODIFIERS=@im=fcitx$' "$OVL/etc/xdg/labwc/environment"; then
    printf '\n# Fcitx 5 (XWayland fallback; Wayland native uses text-input-v3)\nXMODIFIERS=@im=fcitx\n' \
      >> "$OVL/etc/xdg/labwc/environment"
    echo "UPDATED $OVL/etc/xdg/labwc/environment"
  fi
fi

if [ -f "$OVL/etc/xdg/labwc/autostart" ]; then
  if ! grep -q 'fcitx5' "$OVL/etc/xdg/labwc/autostart"; then
    cat >> "$OVL/etc/xdg/labwc/autostart" <<'AUTOSTART'

# Cedryu Type (Fcitx 5 over Wayland text-input-v3)
if [ -x /usr/bin/cedryu-type-ctl ] && [ ! -f "${XDG_CONFIG_HOME:-$HOME/.config}/fcitx5/profile" ]; then
  /usr/bin/cedryu-type-ctl enable >/dev/null 2>&1 || true
fi
command -v fcitx5 >/dev/null 2>&1 && fcitx5 -d >/tmp/cedryu-fcitx5.log 2>&1 &
AUTOSTART
    chmod 0755 "$OVL/etc/xdg/labwc/autostart"
    echo "UPDATED $OVL/etc/xdg/labwc/autostart"
  else
    echo "SKIP    $OVL/etc/xdg/labwc/autostart (fcitx5 already present)"
  fi
fi

# 5. 整合 niri config.kdl（冪等加入 spawn-at-startup "fcitx5" "-d"）
if [ -f "$OVL/etc/xdg/niri/config.kdl" ]; then
  if ! grep -q 'fcitx5' "$OVL/etc/xdg/niri/config.kdl"; then
    cat >> "$OVL/etc/xdg/niri/config.kdl" <<'NIRI'

// Cedryu Type (Fcitx 5 over Wayland text-input-v3)
spawn-at-startup "sh" "-c" "if [ -x /usr/bin/cedryu-type-ctl ] && [ ! -f \"${XDG_CONFIG_HOME:-$HOME/.config}/fcitx5/profile\" ]; then /usr/bin/cedryu-type-ctl enable >/dev/null 2>&1 || true; fi; command -v fcitx5 >/dev/null 2>&1 && exec fcitx5 -d"
NIRI
    echo "UPDATED $OVL/etc/xdg/niri/config.kdl"
  else
    echo "SKIP    $OVL/etc/xdg/niri/config.kdl (fcitx5 already present)"
  fi
fi

echo "TASK B LAYER 4 SESSION INTEGRATION OK"
