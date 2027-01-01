#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

IND="$HOME/dev/cedryu-independent"
OVL="$IND/overlay"
BR="$IND/buildroot"
EXT="$IND/br2-external"
REL="$IND/releases/v0.2.0-niri-aura"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
AR_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc-ar"
STRIP_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip"
PKGCONF="$BR/output/host/bin/pkgconf"

# 1. 升級 Rust 至最新穩定版（niri 26.12 要求 rustc >= 1.88）並加入 gnu 目標
rustup update stable
rustup target add x86_64-unknown-linux-gnu
rustc --version

if ! ldconfig -p 2>/dev/null | grep -q 'libclang\.so'; then
  sudo apt update && sudo apt install -y clang libclang-dev
fi

# 2. 補編極輕量的 libdisplay-info（不觸發 mesa3d 重編）
cd "$BR"
if [ -d "package/libdisplay-info" ]; then
  if ! grep -q '^BR2_PACKAGE_LIBDISPLAY_INFO=y' .config; then
    echo 'BR2_PACKAGE_LIBDISPLAY_INFO=y' >> .config
    make BR2_EXTERNAL="$EXT" olddefconfig
  fi
  make BR2_EXTERNAL="$EXT" libdisplay-info
else
  echo "ERROR: Buildroot 內無 package/libdisplay-info，請貼出訊息改由 br2-external 加入"
  exit 1
fi

# 3. 驗證 sysroot 內所有 niri 依賴庫齊全
export PKG_CONFIG="$PKGCONF"
export PKG_CONFIG_ALLOW_CROSS=1
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
export PKG_CONFIG_LIBDIR="$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig"

for pc in gbm egl wayland-server libudev libseat libinput xkbcommon pangocairo cairo-gobject libdisplay-info dbus-1 pixman-1; do
  if "$PKGCONF" --exists "$pc"; then
    echo "OK   $pc ($("$PKGCONF" --modversion "$pc"))"
  else
    echo "MISS $pc — 請貼出此行排查"
    exit 1
  fi
done

# 4. 取得官方 niri v26.12 並以零 systemd 模式交叉編譯
NIRI_SRC="$IND/rust/niri-src"
mkdir -p "$IND/rust"
if [ ! -d "$NIRI_SRC/.git" ]; then
  rm -rf "$NIRI_SRC"
  git clone --depth 1 --branch v26.12 https://github.com/niri-wm/niri.git "$NIRI_SRC"
fi

cd "$NIRI_SRC"
export CC_x86_64_unknown_linux_gnu="$CC_TARGET"
export AR_x86_64_unknown_linux_gnu="$AR_TARGET"
export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="$CC_TARGET"
export BINDGEN_EXTRA_CLANG_ARGS_x86_64_unknown_linux_gnu="--sysroot=$SYSROOT -I$SYSROOT/usr/include"
export NIRI_BUILD_VERSION_STRING="26.12-cedryu"

cargo build --release \
  --target x86_64-unknown-linux-gnu \
  -p niri \
  --no-default-features \
  --features dbus

install -Dm755 target/x86_64-unknown-linux-gnu/release/niri "$OVL/usr/bin/niri"
"$STRIP_TARGET" "$OVL/usr/bin/niri"
ls -lh "$OVL/usr/bin/niri"

# 5. 部署 Cedryu-Aura 專屬 niri 設定檔（真實 GPU 動態毛玻璃 + 漸層細邊框 + 14px 圓角 + 頂列/Dock/Spotlight）
mkdir -p "$OVL/etc/xdg/niri"
cat > "$OVL/etc/xdg/niri/config.kdl" <<'EOF'
prefer-no-csd

hotkey-overlay {
    skip-at-startup
}

input {
    keyboard {
        xkb {
            layout "us"
        }
        repeat-delay 300
        repeat-rate 35
    }
    touchpad {
        tap
        natural-scroll
    }
    mouse {
        accel-profile "flat"
    }
}

output "Virtual-1" {
    mode "1600x900@60.000"
    scale 1.0
}

layout {
    gaps 14
    center-focused-column "never"
    default-column-width { proportion 0.65; }

    focus-ring {
        off
    }

    border {
        on
        width 1.5
        active-gradient from="#38bdf8" to="#34d399" angle=45
        inactive-color "#243247"
    }

    shadow {
        on
        softness 32
        spread 4
        offset x=0 y=6
        color "#00000070"
    }
}

window-rule {
    geometry-corner-radius 14
    clip-to-geometry true
}

window-rule {
    match app-id="^foot$"
    open-floating true
    opacity 0.90
    background-effect {
        blur true
        xray false
    }
}

window-rule {
    match app-id="^cedryu-panel$"
    open-floating true
    opacity 0.92
    background-effect {
        blur true
        xray false
    }
}

layer-rule {
    match namespace="^cedryu-(topbar|dock|spotlight)$"
    background-effect {
        blur true
        xray false
    }
}

spawn-at-startup "sh" "-c" "if [ -f /usr/share/backgrounds/cedryu-bloom.png ]; then exec swaybg -i /usr/share/backgrounds/cedryu-bloom.png -m fill; else exec swaybg -c '#0B1020'; fi"
spawn-at-startup "/usr/bin/cedryu-shell-bar" "--top"
spawn-at-startup "/usr/bin/cedryu-shell-bar" "--dock"
spawn-at-startup "sh" "-c" "sleep 0.4 && exec foot -T 'Cedryu OS — niri' /usr/bin/cedryu-welcome"

binds {
    Alt+Space  { spawn "/usr/bin/cedryu-launcher"; }
    Mod+Space  { spawn "/usr/bin/cedryu-launcher"; }
    Alt+Return { spawn "foot"; }
    Mod+Return { spawn "foot"; }
    Mod+T      { spawn "foot"; }
    Alt+C      { spawn "foot" "--app-id=cedryu-panel" "-T" "Cedryu Control Center" "/usr/bin/cedryu-panel"; }
    Mod+C      { spawn "foot" "--app-id=cedryu-panel" "-T" "Cedryu Control Center" "/usr/bin/cedryu-panel"; }

    Alt+Q       { close-window; }
    Alt+F4      { close-window; }
    Mod+Q       { close-window; }
    Alt+V       { toggle-window-floating; }
    Mod+V       { toggle-window-floating; }
    Mod+F       { maximize-column; }
    Mod+Shift+F { fullscreen-window; }
    Mod+O       { toggle-overview; }
    Alt+Tab     { focus-column-right; }

    Alt+Left  { focus-column-left; }
    Alt+Right { focus-column-right; }
    Alt+Up    { focus-window-up; }
    Alt+Down  { focus-window-down; }
    Mod+Left  { focus-column-left; }
    Mod+Right { focus-column-right; }

    Mod+1 { focus-workspace 1; }
    Mod+2 { focus-workspace 2; }
    Mod+3 { focus-workspace 3; }
    Mod+4 { focus-workspace 4; }
    Alt+1 { focus-workspace 1; }
    Alt+2 { focus-workspace 2; }

    Mod+Shift+E { quit; }
}
EOF

# 6. 更新 cedryu-session：有 3D VirGL/GPU 時預設啟動 niri，無 3D 時自動降級回 labwc 防黑屏
cat > "$OVL/usr/bin/cedryu-session" <<'EOF'
#!/bin/sh
UID_NUM="$(id -u)"
export XDG_RUNTIME_DIR="/run/user/${UID_NUM}"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 0700 "$XDG_RUNTIME_DIR"

export XDG_SESSION_TYPE=wayland
[ -S /run/seatd.sock ] && export SEATD_SOCK=/run/seatd.sock

mkdir -p "$HOME/.config/niri" "$HOME/.config/labwc"
if [ ! -f "$HOME/.config/niri/.custom" ] && [ -f /etc/xdg/niri/config.kdl ]; then
  cp -f /etc/xdg/niri/config.kdl "$HOME/.config/niri/config.kdl"
fi
if [ ! -f "$HOME/.config/labwc/.custom" ]; then
  for f in rc.xml menu.xml environment autostart; do
    [ -f "/etc/xdg/labwc/$f" ] && cp -f "/etc/xdg/labwc/$f" "$HOME/.config/labwc/$f"
  done
  chmod 0755 "$HOME/.config/labwc/autostart" 2>/dev/null || true
fi

HAS_3D=1
if [ -f /sys/class/drm/card0/device/vendor ]; then
  VENDOR="$(cat /sys/class/drm/card0/device/vendor 2>/dev/null)"
  if [ "$VENDOR" = "0x1af4" ] || [ "$VENDOR" = "0x1234" ]; then
    if ! dmesg 2>/dev/null | grep -qiE 'virgl|\+virgl'; then
      HAS_3D=0
    fi
    export WLR_NO_HARDWARE_CURSORS=1
  fi
else
  HAS_3D=0
fi

WANT_WM="${CEDRYU_WM:-niri}"
if [ "$WANT_WM" = "niri" ] && [ -x /usr/bin/niri ] && [ "$HAS_3D" = "1" ]; then
  export XDG_CURRENT_DESKTOP=niri
  if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- niri --session >/tmp/niri.log 2>&1
  else
    exec niri --session >/tmp/niri.log 2>&1
  fi
else
  [ "$HAS_3D" = "0" ] && export WLR_RENDERER=pixman
  export WLR_NO_HARDWARE_CURSORS=1
  export XDG_CURRENT_DESKTOP=labwc:wlroots
  echo "NOTE: 3D VirGL disabled or fallback selected; launching labwc" >/tmp/niri.log
  if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- labwc >/tmp/labwc.log 2>&1
  else
    exec labwc >/tmp/labwc.log 2>&1
  fi
fi
EOF
chmod 0755 "$OVL/usr/bin/cedryu-session"

cat > "$OVL/usr/bin/cedryu-welcome" <<'EOF'
#!/bin/sh
clear
printf '\n'
printf '  \033[38;2;56;189;248m◆  Cedryu OS 0.2.0\033[0m   \033[38;2;148;163;184mPure Rust niri · Real GPU Frosted Blur\033[0m\n\n'
printf '  \033[38;2;148;163;184mKernel\033[0m     %s\n' "$(uname -r)"
printf '  \033[38;2;148;163;184mSession\033[0m    %s\n' "${XDG_CURRENT_DESKTOP:-wayland}"
printf '  \033[38;2;148;163;184mKeys\033[0m       Alt+Space 毛玻璃搜尋 · Alt+Enter 終端 · Alt+V 浮動/捲動平鋪 · Mod+O 全景總覽\n\n'
printf '  \033[48;2;28;37;56m   \033[48;2;251;113;133m   \033[48;2;52;211;153m   \033[48;2;251;191;36m   \033[48;2;56;189;248m   \033[48;2;167;139;250m   \033[48;2;45;212;191m   \033[0m\n\n'
export PS1='cedryu › '
exec /bin/sh -i
EOF
chmod 0755 "$OVL/usr/bin/cedryu-welcome"

cd "$BR"
make BR2_EXTERNAL="$EXT"
fsck.erofs "$BR/output/images/rootfs.erofs" && echo "CEDRYU NIRI GPU BLUR IMAGE OK"
mkdir -p "$REL"
cp -f "$BR/output/images/rootfs.erofs" "$REL/"
