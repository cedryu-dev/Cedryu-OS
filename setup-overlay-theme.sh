#!/usr/bin/env bash
set -euo pipefail
IND="$HOME/dev/cedryu-independent"
OVL="$IND/overlay"
BR="$IND/buildroot"

mkdir -p "$OVL/etc/sway" \
         "$OVL/etc/xdg/foot" \
         "$OVL/etc/fonts" \
         "$OVL/etc/init.d" \
         "$OVL/etc/profile.d" \
         "$OVL/etc/sudoers.d" \
         "$OVL/usr/bin" \
         "$OVL/usr/share/backgrounds" \
         "$OVL/usr/share/fonts/cedryu"

python3 - "$OVL/usr/share/backgrounds/cedryu-slate.png" <<'PYEOF'
import sys, zlib, struct

path = sys.argv[1]
w, h = 1920, 1080
bayer = ((0, 8, 2, 10), (12, 4, 14, 6), (3, 11, 1, 9), (15, 7, 13, 5))
rows = []
for y in range(h):
    ny = y / h
    by = bayer[y & 3]
    row = bytearray(1 + w * 3)
    dy1_sq = ((ny - 0.28) * 1.15) ** 2
    dy2_sq = ((ny - 0.82) * 1.35) ** 2
    br, bg, bb = 13.0 + 9.0 * ny, 17.0 + 13.0 * ny, 24.0 + 18.0 * ny
    idx = 1
    for x in range(w):
        nx = x / w
        g1 = (1.0 / (1.0 + ((nx - 0.68) ** 2 + dy1_sq) * 6.5)) ** 2
        g2 = (1.0 / (1.0 + ((nx - 0.22) ** 2 + dy2_sq) * 8.0)) ** 2
        d = (by[x & 3] - 7.5) * 0.09
        r = int(br + 34.0 * g1 + 26.0 * g2 + d)
        g = int(bg + 72.0 * g1 + 32.0 * g2 + d)
        b = int(bb + 74.0 * g1 + 28.0 * g2 + d)
        row[idx]     = max(0, min(255, r))
        row[idx + 1] = max(0, min(255, g))
        row[idx + 2] = max(0, min(255, b))
        idx += 3
    rows.append(bytes(row))

comp = zlib.compress(b"".join(rows), 6)
def chunk(t, d):
    return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xFFFFFFFF)
ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
with open(path, "wb") as f:
    f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", comp) + chunk(b"IEND", b""))
PYEOF

for f in /usr/share/fonts/truetype/jetbrains-mono/JetBrainsMono-Regular.ttf \
         /usr/share/fonts/truetype/jetbrains-mono/JetBrainsMono-Bold.ttf \
         /usr/share/fonts/truetype/wqy/wqy-microhei.ttc; do
  [ -f "$f" ] && cp -f "$f" "$OVL/usr/share/fonts/cedryu/"
done

cat > "$OVL/etc/fonts/local.conf" <<'EOF'
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
  <match target="font">
    <edit name="antialias" mode="assign"><bool>true</bool></edit>
    <edit name="hinting" mode="assign"><bool>true</bool></edit>
    <edit name="hintstyle" mode="assign"><const>hintslight</const></edit>
  </match>
  <alias>
    <family>monospace</family>
    <prefer>
      <family>JetBrains Mono</family>
      <family>DejaVu Sans Mono</family>
      <family>WenQuanYi Micro Hei Mono</family>
      <family>WenQuanYi Micro Hei</family>
    </prefer>
  </alias>
  <alias>
    <family>sans-serif</family>
    <prefer>
      <family>DejaVu Sans</family>
      <family>WenQuanYi Micro Hei</family>
    </prefer>
  </alias>
</fontconfig>
EOF

echo "cedryu02000000000000000000000001" > "$OVL/etc/machine-id"
echo "%wheel ALL=(ALL) NOPASSWD: ALL" > "$OVL/etc/sudoers.d/cedryu"
cat > "$OVL/etc/motd" <<'EOF'
Cedryu OS 0.2.0 Ultimate — Zero-Distro Pure Wayland + Rust
EOF

FOOT_VER="$(awk -F= '/^FOOT_VERSION/ {gsub(/[ \t]/, "", $2); print $2}' "$BR/package/foot/foot.mk")"
if [ -n "$FOOT_VER" ] && [ "$(printf '1.18.0\n%s\n' "$FOOT_VER" | sort -V | head -n1)" = "1.18.0" ]; then
  FOOT_COLOR_SEC="colors-dark"
else
  FOOT_COLOR_SEC="colors"
fi

cat > "$OVL/etc/xdg/foot/foot.ini" <<EOF
font=JetBrains Mono:size=10.5,WenQuanYi Micro Hei:size=10.5
pad=18x16 center
initial-window-size-pixels=860x520

[cursor]
style=beam
blink=yes

[${FOOT_COLOR_SEC}]
alpha=0.94
background=11151c
foreground=d8dee9
regular0=161c26
regular1=e06c75
regular2=7ec49e
regular3=e0b46b
regular4=6ea4d8
regular5=b98fd8
regular6=6eb5ae
regular7=c8d1e0
bright0=4c5a70
bright1=eb7e86
bright2=92d4b0
bright3=ebd48c
bright4=88b8e6
bright5=cca6e8
bright6=86ccc5
bright7=eef2f8
EOF

cat > "$OVL/etc/sway/config" <<'EOF'
set $mod Mod1
set $sup Mod4
set $term foot
set $menu wmenu-run -i -p "Cedryu › " -f "JetBrains Mono 10.5" -N 11151c -n d8dee9 -M 19202b -m 6eb5ae -S 6eb5ae -s 11151c
set $panel sh -c 'swaymsg "[app_id=cedryu-panel] kill" >/dev/null 2>&1; exec foot --app-id=cedryu-panel -T "Cedryu Control Center" /usr/bin/cedryu-panel'

font pango:JetBrains Mono, WenQuanYi Micro Hei 9.5
output * bg /usr/share/backgrounds/cedryu-slate.png fill

default_border pixel 2
default_floating_border pixel 2
gaps inner 10
gaps outer 4
smart_borders off
floating_modifier $mod normal

client.focused          #6eb5ae #19202b #d8dee9 #e0b46b #6eb5ae
client.focused_inactive #2a3546 #141a23 #8494aa #2a3546 #2a3546
client.unfocused        #1e2633 #11151c #6b7a8f #1e2633 #1e2633
client.urgent           #e06c75 #19202b #d8dee9 #e06c75 #e06c75

for_window [app_id="cedryu-panel"] floating enable, border pixel 2, resize set 760 px 460 px, move position center

input "type:keyboard" {
    xkb_layout us
}

bindsym $mod+Return exec $term
bindsym $sup+Return exec $term
bindsym $mod+d exec $menu
bindsym $sup+d exec $menu
bindsym $mod+c exec $panel
bindsym $sup+c exec $panel
bindsym $mod+q kill
bindsym $mod+Shift+q kill
bindsym $mod+f fullscreen
bindsym $mod+space floating toggle
bindsym $mod+Shift+r reload
bindsym $mod+Shift+e exit

bindsym $mod+Left focus left
bindsym $mod+Down focus down
bindsym $mod+Up focus up
bindsym $mod+Right focus right
bindsym $mod+Shift+Left move left
bindsym $mod+Shift+Down move down
bindsym $mod+Shift+Up move up
bindsym $mod+Shift+Right move right

bindsym $mod+1 workspace number 1
bindsym $mod+2 workspace number 2
bindsym $mod+3 workspace number 3
bindsym $mod+4 workspace number 4
bindsym $mod+Shift+1 move container to workspace number 1
bindsym $mod+Shift+2 move container to workspace number 2
bindsym $mod+Shift+3 move container to workspace number 3
bindsym $mod+Shift+4 move container to workspace number 4

bar {
    position top
    height 30
    status_command /usr/bin/cedryu-bar
    workspace_min_width 30
    pango_markup disabled
    colors {
        background #0f131a
        statusline #d8dee9
        separator  #263142
        focused_workspace  #6eb5ae #6eb5ae #0f131a
        active_workspace   #2a3546 #19202b #d8dee9
        inactive_workspace #0f131a #0f131a #7c8ca3
        urgent_workspace   #e06c75 #e06c75 #0f131a
    }
}

exec foot -T "Cedryu Welcome" sh -c 'printf "\n  \033[38;2;110;181;174m◆ Cedryu OS 0.2.0 Ultimate\033[0m — Zero-Distro Pure Wayland + Rust\n  \033[38;2;132;148;170m快捷鍵: Alt+Enter 終端機 | Alt+D 啟動器 | Alt+C 控制中心 | Alt+Q 關閉視窗（上方狀態列可直接點擊）\033[0m\n\n"; exec /bin/sh -l'
EOF

cat > "$OVL/etc/init.d/S15cedryu-storage" <<'EOF'
#!/bin/sh
case "$1" in
  start)
    modprobe zram 2>/dev/null || true
    if [ -e /sys/block/zram0/disksize ] && ! grep -q zram0 /proc/swaps 2>/dev/null; then
      echo 536870912 > /sys/block/zram0/disksize 2>/dev/null || true
      mkswap /dev/zram0 >/dev/null 2>&1 && swapon -p 100 /dev/zram0 2>/dev/null || true
    fi
    mkdir -p /data
    modprobe ext4 2>/dev/null || true
    if [ -b /dev/vdb ]; then
      if ! mount -t ext4 -o noatime /dev/vdb /data 2>/dev/null; then
        if command -v mkfs.ext4 >/dev/null 2>&1; then
          mkfs.ext4 -F -L CEDRYU_DATA /dev/vdb >/dev/null 2>&1 || true
          mount -t ext4 -o noatime /dev/vdb /data 2>/dev/null || true
        fi
      fi
    fi
    if grep -q ' /data ' /proc/mounts 2>/dev/null; then
      mkdir -p /data/home/cedryu /data/etc
      chown -R cedryu:cedryu /data/home/cedryu 2>/dev/null || true
      mount --bind /data/home/cedryu /home/cedryu 2>/dev/null || true
    else
      mount -t tmpfs -o size=128M,mode=0755 tmpfs /home 2>/dev/null || true
      mkdir -p /home/cedryu
      chown -R cedryu:cedryu /home/cedryu 2>/dev/null || true
    fi
    ;;
  stop)
    umount /home/cedryu 2>/dev/null || true
    umount /data 2>/dev/null || true
    swapoff /dev/zram0 2>/dev/null || true
    ;;
esac
exit 0
EOF

cat > "$OVL/usr/bin/cedryu-session" <<'EOF'
#!/bin/sh
UID_NUM="$(id -u)"
export XDG_RUNTIME_DIR="/run/user/${UID_NUM}"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 0700 "$XDG_RUNTIME_DIR"

export XDG_SESSION_TYPE=wayland
export XDG_CURRENT_DESKTOP=sway
export SEATD_SOCK=/run/seatd.sock

if [ -f /sys/class/drm/card0/device/vendor ]; then
  VENDOR="$(cat /sys/class/drm/card0/device/vendor 2>/dev/null)"
  if [ "$VENDOR" = "0x1af4" ] || [ "$VENDOR" = "0x1234" ]; then
    if ! dmesg 2>/dev/null | grep -qi 'virgl.*enabled\|+virgl'; then
      export WLR_RENDERER=pixman
    fi
    export WLR_NO_HARDWARE_CURSORS=1
  fi
else
  export WLR_RENDERER=pixman
  export WLR_NO_HARDWARE_CURSORS=1
fi

if command -v dbus-run-session >/dev/null 2>&1; then
  exec dbus-run-session -- sway >/tmp/sway.log 2>&1
else
  exec sway >/tmp/sway.log 2>&1
fi
EOF

cat > "$OVL/etc/profile.d/cedryu-desktop.sh" <<'EOF'
#!/bin/sh
export LANG=C.UTF-8
export TZ=Asia/Taipei
if [ -z "$WAYLAND_DISPLAY" ] && [ "$(tty 2>/dev/null)" = "/dev/tty1" ]; then
  echo "Starting Cedryu OS Wayland Desktop..."
  if ! /usr/bin/cedryu-session; then
    echo "Wayland session exited. Check /tmp/sway.log"
  fi
fi
EOF

chmod 0755 "$OVL/etc/init.d/S15cedryu-storage" \
           "$OVL/usr/bin/cedryu-session" \
           "$OVL/etc/profile.d/cedryu-desktop.sh"

GROUPS_CSV="$(awk -F: '$1 ~ /^(video|input|render|tty|wheel|audio)$/ {print $1}' \
  "$BR/system/skeleton/etc/group" | paste -sd, -)"
cat > "$IND/users.table" <<EOF
cedryu -1 cedryu -1 =cedryu /home/cedryu /bin/sh ${GROUPS_CSV} Cedryu Desktop User
EOF

cat > "$IND/post-build-cedryu.sh" <<'EOF'
#!/bin/sh
set -e
TARGET_DIR="$1"
KSRC="$HOME/dev/cedryu-kernel/linux-6.18.71"
KMOD_CACHE="$HOME/dev/cedryu-independent/.kmods-staged"

mkdir -p "$TARGET_DIR/data" "$TARGET_DIR/home/cedryu"
[ -f "$TARGET_DIR/etc/sudoers.d/cedryu" ] && chmod 0440 "$TARGET_DIR/etc/sudoers.d/cedryu"

if [ -f "$KSRC/.config" ] && grep -q '=m$' "$KSRC/.config"; then
  if [ ! -d "$KMOD_CACHE/lib/modules" ]; then
    mkdir -p "$KMOD_CACHE"
    make -C "$KSRC" INSTALL_MOD_PATH="$KMOD_CACHE" INSTALL_MOD_STRIP=1 modules_install >/dev/null
    rm -f "$KMOD_CACHE"/lib/modules/*/build "$KMOD_CACHE"/lib/modules/*/source
  fi
  mkdir -p "$TARGET_DIR/lib/modules"
  rsync -a --delete "$KMOD_CACHE/lib/modules/" "$TARGET_DIR/lib/modules/"
fi

if [ -f "$TARGET_DIR/etc/inittab" ]; then
  sed -i '/^tty1::/d' "$TARGET_DIR/etc/inittab"
  echo 'tty1::respawn:/bin/login -f cedryu' >> "$TARGET_DIR/etc/inittab"
fi
EOF
chmod 0755 "$IND/post-build-cedryu.sh"

ls -lh "$OVL/usr/share/backgrounds/cedryu-slate.png" "$IND/users.table" "$IND/post-build-cedryu.sh"
