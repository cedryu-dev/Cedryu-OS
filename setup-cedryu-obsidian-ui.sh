#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH

IND="$HOME/dev/cedryu-independent"
OVL="$IND/overlay"
BR="$IND/buildroot"
EXT="$IND/br2-external"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
SCANNER="$BR/output/host/bin/wayland-scanner"
PKGCONF="$BR/output/host/bin/pkgconf"

mkdir -p "$OVL/etc/xdg/labwc" \
         "$OVL/usr/share/themes/Cedryu-Obsidian/openbox-3" \
         "$OVL/usr/share/fonts/cedryu" \
         "$OVL/etc/fonts" \
         "$OVL/etc/xdg/foot" \
         "$OVL/etc/profile.d" \
         "$OVL/etc/udev/rules.d" \
         "$OVL/etc/init.d" \
         "$OVL/usr/bin"

# 1. 抓取台灣開源字型 TASA Orbiter 與 TASA Explorer
TMP_FONT="$(mktemp -d)"
if git clone --depth 1 https://github.com/localremotetw/TASA-Typeface-Collection.git "$TMP_FONT/tasa" >/dev/null 2>&1; then
  find "$TMP_FONT/tasa" -type f \( -iname '*TASA*Orbiter*.ttf' -o -iname '*TASA*Orbiter*.otf' -o -iname '*TASA*Explorer*.ttf' -o -iname '*TASA*Explorer*.otf' \) \
    -exec cp -f {} "$OVL/usr/share/fonts/cedryu/" \; 2>/dev/null || true
fi
rm -rf "$TMP_FONT"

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
    <family>sans-serif</family>
    <prefer>
      <family>TASA Orbiter</family>
      <family>TASA Explorer</family>
      <family>DejaVu Sans</family>
      <family>WenQuanYi Micro Hei</family>
    </prefer>
  </alias>
  <alias>
    <family>monospace</family>
    <prefer>
      <family>JetBrains Mono</family>
      <family>DejaVu Sans Mono</family>
      <family>WenQuanYi Micro Hei Mono</family>
      <family>WenQuanYi Micro Hei</family>
    </prefer>
  </alias>
</fontconfig>
EOF

# 2. 部署 Cedryu-Obsidian Openbox-3 主題檔
cat > "$OVL/usr/share/themes/Cedryu-Obsidian/openbox-3/themerc" <<'EOF'
# Cedryu OS — Obsidian × Emerald × Cyan Theme

border.width: 2
padding.height: 7
padding.width: 10
window.titlebar.height: 34
window.button.width: 26
window.button.height: 26
window.button.spacing: 4

window.active.border.color: #38BDF8
window.active.title.bg: flat solid
window.active.title.bg.color: #13202E
window.active.label.text.color: #F1F5F9
window.active.label.text.justify: left
window.active.button.unpressed.image.color: #CBD5E1
window.active.button.hover.bg.color: #1E293B
window.active.button.close.hover.bg.color: #F43F5E
window.active.button.close.hover.image.color: #F1F5F9

window.inactive.border.color: #1E293B
window.inactive.title.bg: flat solid
window.inactive.title.bg.color: #0E1621
window.inactive.label.text.color: #64748B
window.inactive.button.unpressed.image.color: #475569

menu.width.min: 180
menu.width.max: 320
menu.border.width: 1
menu.border.color: #1E293B
menu.items.bg: flat solid
menu.items.bg.color: #13202E
menu.items.text.color: #F1F5F9
menu.items.active.bg: flat solid
menu.items.active.bg.color: #0F2922
menu.items.active.text.color: #6EE7B7
menu.separator.width: 1
menu.separator.color: #1E293B

osd.bg: flat solid
osd.bg.color: #13202E
osd.border.width: 1
osd.border.color: #38BDF8
osd.label.text.color: #F1F5F9
osd.window-switcher.width: 560
osd.window-switcher.padding: 12
osd.window-switcher.item.padding.y: 8
osd.window-switcher.item.active.border.width: 1
osd.window-switcher.item.active.border.color: #10B981

snapping.overlay.region.bg.enabled: yes
snapping.overlay.region.bg.color: #38BDF820
snapping.overlay.region.border.width: 2
snapping.overlay.region.border.color: #38BDF8
EOF

# 3. 輔助命令腳本（讓 rc.xml / menu.xml 保持純淨合法 XML，無特殊字元轉義風險）
cat > "$OVL/usr/bin/cedryu-launcher" <<'EOF'
#!/bin/sh
if command -v fuzzel >/dev/null 2>&1; then
  exec fuzzel
else
  exec wmenu-run -i -p 'Cedryu › ' -f 'TASA Orbiter 10.5' \
    -N 13202e -n f1f5f9 -M 0f2922 -m 6ee7b7 -S 38bdf8 -s 090e14
fi
EOF

cat > "$OVL/usr/bin/cedryu-screenshot" <<'EOF'
#!/bin/sh
if command -v grim >/dev/null 2>&1 && command -v slurp >/dev/null 2>&1 && command -v wl-copy >/dev/null 2>&1; then
  grim -g "$(slurp)" - | wl-copy
fi
EOF

cat > "$OVL/usr/bin/cedryu-lock" <<'EOF'
#!/bin/sh
command -v swaylock >/dev/null 2>&1 && exec swaylock -f -c 090E14
EOF
chmod 0755 "$OVL/usr/bin/cedryu-launcher" "$OVL/usr/bin/cedryu-screenshot" "$OVL/usr/bin/cedryu-lock"

# 4. 部署 labwc 設定：rc.xml、menu.xml、environment、autostart
cat > "$OVL/etc/xdg/labwc/rc.xml" <<'EOF'
<?xml version="1.0"?>
<labwc_config>
  <core>
    <decoration>server</decoration>
    <gap>6</gap>
    <adaptiveSync>yes</adaptiveSync>
    <allowTearing>yes</allowTearing>
  </core>

  <theme>
    <name>Cedryu-Obsidian</name>
    <cornerRadius>12</cornerRadius>
    <keepBorder>yes</keepBorder>
    <dropShadows>no</dropShadows>
    <titlebar>
      <layout>icon:iconify,max,close</layout>
      <showTitle>yes</showTitle>
    </titlebar>
    <font place="ActiveWindow">
      <name>TASA Orbiter</name>
      <size>11</size>
      <weight>semibold</weight>
    </font>
    <font place="InactiveWindow">
      <name>TASA Orbiter</name>
      <size>11</size>
      <weight>normal</weight>
    </font>
    <font place="MenuHeader">
      <name>TASA Explorer</name>
      <size>11</size>
      <weight>bold</weight>
    </font>
    <font place="MenuItem">
      <name>TASA Orbiter</name>
      <size>10</size>
      <weight>normal</weight>
    </font>
    <font place="OnScreenDisplay">
      <name>TASA Orbiter</name>
      <size>11</size>
      <weight>medium</weight>
    </font>
  </theme>

  <desktops number="4" />

  <snapping>
    <range>10</range>
    <topMaximize>yes</topMaximize>
    <notifyClient>always</notifyClient>
    <overlay enabled="yes">
      <delay inner="300" outer="300" />
    </overlay>
  </snapping>

  <regions>
    <region name="left-half"    x="0%"    y="0%"  width="50%" height="100%" />
    <region name="right-half"   x="50%"   y="0%"  width="50%" height="100%" />
    <region name="golden-read"  x="17.5%" y="0%"  width="65%" height="100%" />
    <region name="top-left"     x="0%"    y="0%"  width="50%" height="50%"  />
    <region name="top-right"    x="50%"   y="0%"  width="50%" height="50%"  />
    <region name="bottom-left"  x="0%"    y="50%" width="50%" height="50%"  />
    <region name="bottom-right" x="50%"   y="50%" width="50%" height="50%"  />
  </regions>

  <libinput>
    <device category="default">
      <naturalScroll>no</naturalScroll>
      <accelProfile>flat</accelProfile>
    </device>
    <device category="touch">
      <naturalScroll>yes</naturalScroll>
      <tap>yes</tap>
      <tapButtonMap>lrm</tapButtonMap>
      <middleEmulation>yes</middleEmulation>
      <disableWhileTyping>yes</disableWhileTyping>
    </device>
  </libinput>

  <keyboard>
    <default />
    <repeatRate>35</repeatRate>
    <repeatDelay>300</repeatDelay>

    <keybind key="A-Space"><action name="Execute" command="/usr/bin/cedryu-launcher" /></keybind>
    <keybind key="W-Return"><action name="Execute" command="foot" /></keybind>
    <keybind key="A-Return"><action name="Execute" command="foot" /></keybind>
    <keybind key="W-c"><action name="Execute" command="foot --app-id=cedryu-panel -T 'Cedryu Control Center' /usr/bin/cedryu-panel" /></keybind>
    <keybind key="A-c"><action name="Execute" command="foot --app-id=cedryu-panel -T 'Cedryu Control Center' /usr/bin/cedryu-panel" /></keybind>
    <keybind key="W-S-s"><action name="Execute" command="/usr/bin/cedryu-screenshot" /></keybind>
    <keybind key="Print"><action name="Execute" command="/usr/bin/cedryu-screenshot" /></keybind>
    <keybind key="W-l"><action name="Execute" command="/usr/bin/cedryu-lock" /></keybind>

    <keybind key="A-F4"><action name="Close" /></keybind>
    <keybind key="W-q"><action name="Close" /></keybind>
    <keybind key="W-d"><action name="ToggleShowDesktop" /></keybind>
    <keybind key="W-Up"><action name="ToggleMaximize" /></keybind>
    <keybind key="W-Left"><action name="SnapToRegion" region="left-half" /></keybind>
    <keybind key="W-Right"><action name="SnapToRegion" region="right-half" /></keybind>
    <keybind key="W-g"><action name="SnapToRegion" region="golden-read" /></keybind>
    <keybind key="A-Tab"><action name="NextWindow" /></keybind>

    <keybind key="W-1"><action name="GoToDesktop" to="1" /></keybind>
    <keybind key="W-2"><action name="GoToDesktop" to="2" /></keybind>
    <keybind key="W-3"><action name="GoToDesktop" to="3" /></keybind>
    <keybind key="W-4"><action name="GoToDesktop" to="4" /></keybind>
    <keybind key="C-A-Left"><action name="GoToDesktop" to="left" wrap="no" /></keybind>
    <keybind key="C-A-Right"><action name="GoToDesktop" to="right" wrap="no" /></keybind>

    <keybind key="W-S-r"><action name="Reconfigure" /></keybind>
  </keyboard>

  <mouse>
    <default />
    <context name="Frame">
      <mousebind button="W-Left" action="Drag"><action name="Move" /></mousebind>
      <mousebind button="W-Right" action="Drag"><action name="Resize" /></mousebind>
    </context>
  </mouse>

  <windowSwitcher show="yes" preview="yes" outlines="yes">
    <fields>
      <field content="trimmed_identifier" width="25%" />
      <field content="title" width="75%" />
    </fields>
  </windowSwitcher>
</labwc_config>
EOF

cat > "$OVL/etc/xdg/labwc/menu.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<openbox_menu>
  <menu id="root-menu" label="Cedryu OS">
    <item label="終端機 (Foot)">
      <action name="Execute" command="foot" />
    </item>
    <item label="應用程式啟動器 (Alt+Space)">
      <action name="Execute" command="/usr/bin/cedryu-launcher" />
    </item>
    <item label="Cedryu 控制中心 (Alt+C)">
      <action name="Execute" command="foot --app-id=cedryu-panel -T 'Cedryu Control Center' /usr/bin/cedryu-panel" />
    </item>
    <separator />
    <item label="重載桌面設定 (Reconfigure)">
      <action name="Reconfigure" />
    </item>
    <item label="重新啟動系統">
      <action name="Execute" command="sudo /sbin/reboot" />
    </item>
    <item label="安全關機">
      <action name="Execute" command="sudo /sbin/poweroff" />
    </item>
  </menu>
</openbox_menu>
EOF

cat > "$OVL/etc/xdg/labwc/environment" <<'EOF'
XDG_CURRENT_DESKTOP=labwc:wlroots
XCURSOR_SIZE=24
MOZ_ENABLE_WAYLAND=1
QT_QPA_PLATFORM=wayland
ELECTRON_OZONE_PLATFORM_HINT=auto
EOF

cat > "$OVL/etc/xdg/labwc/autostart" <<'EOF'
#!/bin/sh
swaybg -c '#090E14' >/dev/null 2>&1 &

if command -v waybar >/dev/null 2>&1; then
  waybar >/dev/null 2>&1 &
elif [ -x /usr/bin/cedryu-island-bar ]; then
  /usr/bin/cedryu-island-bar >/tmp/cedryu-bar.log 2>&1 &
fi

command -v mako >/dev/null 2>&1 && mako >/dev/null 2>&1 &
if command -v swayidle >/dev/null 2>&1 && command -v swaylock >/dev/null 2>&1; then
  swayidle -w \
    timeout 300 'swaylock -f -c 090E14' \
    timeout 420 'wlopm --off "*"' \
    resume 'wlopm --on "*"' \
    before-sleep 'swaylock -f -c 090E14' >/dev/null 2>&1 &
fi

(sleep 0.3 && exec foot -T "Cedryu OS — Obsidian" /usr/bin/cedryu-welcome) >/dev/null 2>&1 &
EOF
chmod 0755 "$OVL/etc/xdg/labwc/autostart"

# 5. foot 終端機套用 Obsidian × Emerald × Cyan 色票與歡迎頁
FOOT_VER="$(awk -F= '/^FOOT_VERSION/ {gsub(/[ \t]/, "", $2); print $2}' "$BR/package/foot/foot.mk")"
if [ -n "$FOOT_VER" ] && [ "$(printf '1.18.0\n%s\n' "$FOOT_VER" | sort -V | head -n1)" = "1.18.0" ]; then
  FOOT_COLOR_SEC="colors-dark"
else
  FOOT_COLOR_SEC="colors"
fi

cat > "$OVL/etc/xdg/foot/foot.ini" <<EOF
font=JetBrains Mono:size=10.5,WenQuanYi Micro Hei:size=10.5
pad=20x16 center
initial-window-size-pixels=760x440

[cursor]
style=beam
blink=yes

[${FOOT_COLOR_SEC}]
alpha=0.96
background=090e14
foreground=f1f5f9
regular0=13202e
regular1=f43f5e
regular2=10b981
regular3=f59e0b
regular4=38bdf8
regular5=a78bfa
regular6=6ee7b7
regular7=cbd5e1
bright0=475569
bright1=fb7185
bright2=34d399
bright3=fbbf24
bright4=7dd3fc
bright5=c4b5fd
bright6=99f6e4
bright7=f8fafc
EOF

cat > "$OVL/usr/bin/cedryu-welcome" <<'EOF'
#!/bin/sh
clear
printf '\n'
printf '  \033[38;2;16;185;129m◆  Cedryu OS\033[0m   \033[38;2;100;116;139mObsidian × Emerald × Cyan · labwc Wayland\033[0m\n\n'
printf '  \033[38;2;100;116;139mKernel\033[0m     %s\n' "$(uname -r)"
printf '  \033[38;2;100;116;139mWindow\033[0m     labwc 0.20.2 (SSD 12px 圓角 · 拖曳貼齊 · 65%% 黃金閱讀)\n'
printf '  \033[38;2;100;116;139mShortcuts\033[0m  Alt+Space 啟動器 · Alt+Enter 終端 · Alt+Tab 切窗 · 右鍵桌面選單\n\n'
printf '  \033[48;2;19;32;46m   \033[48;2;16;185;129m   \033[48;2;110;231;183m   \033[48;2;56;189;248m   \033[48;2;244;63;94m   \033[48;2;241;245;249m   \033[0m\n\n'
export PS1='cedryu › '
exec /bin/sh -i
EOF
chmod 0755 "$OVL/usr/bin/cedryu-welcome"

# 6. 切換 cedryu-session 啟動 labwc，並修齊 locale / eth0 / zram
cat > "$OVL/usr/bin/cedryu-session" <<'EOF'
#!/bin/sh
UID_NUM="$(id -u)"
export XDG_RUNTIME_DIR="/run/user/${UID_NUM}"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 0700 "$XDG_RUNTIME_DIR"

export XDG_SESSION_TYPE=wayland
export XDG_CURRENT_DESKTOP=labwc:wlroots
[ -S /run/seatd.sock ] && export SEATD_SOCK=/run/seatd.sock

mkdir -p "$HOME/.config/labwc"
if [ ! -f "$HOME/.config/labwc/.custom" ]; then
  for f in rc.xml menu.xml environment autostart; do
    [ -f "/etc/xdg/labwc/$f" ] && cp -f "/etc/xdg/labwc/$f" "$HOME/.config/labwc/$f"
  done
  chmod 0755 "$HOME/.config/labwc/autostart" 2>/dev/null || true
fi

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
  exec dbus-run-session -- labwc >/tmp/labwc.log 2>&1
else
  exec labwc >/tmp/labwc.log 2>&1
fi
EOF
chmod 0755 "$OVL/usr/bin/cedryu-session"

cat > "$OVL/etc/profile.d/cedryu-desktop.sh" <<'EOF'
#!/bin/sh
export TZ=Asia/Taipei
if [ -f /usr/lib/locale/locale-archive ] || [ -d /usr/lib/locale/en_US.utf8 ]; then
  export LANG=en_US.UTF-8
elif [ -d /usr/lib/locale/C.utf8 ]; then
  export LANG=C.UTF-8
else
  export LANG=C
fi
if [ -z "$WAYLAND_DISPLAY" ] && [ "$(tty 2>/dev/null)" = "/dev/tty1" ]; then
  echo "Starting Cedryu OS (labwc Obsidian)..."
  if ! /usr/bin/cedryu-session; then
    echo "Wayland session exited. Check /tmp/labwc.log"
  fi
fi
EOF
chmod 0755 "$OVL/etc/profile.d/cedryu-desktop.sh"

ln -sfn /dev/null "$OVL/etc/udev/rules.d/80-net-name-slot.rules"

cat > "$OVL/etc/init.d/S15cedryu-storage" <<'EOF'
#!/bin/sh
LOG=/tmp/cedryu-storage.log
case "$1" in
  start)
    modprobe zram 2>/dev/null || true
    if [ -e /sys/block/zram0/disksize ] && ! grep -q zram0 /proc/swaps 2>/dev/null; then
      if [ "$(cat /sys/block/zram0/disksize 2>/dev/null)" = "0" ]; then
        echo 536870912 > /sys/block/zram0/disksize 2>>"$LOG" || true
      fi
      mkswap /dev/zram0 >>"$LOG" 2>&1 || true
      swapon -p 100 /dev/zram0 >>"$LOG" 2>&1 || swapon /dev/zram0 >>"$LOG" 2>&1 || true
    fi
    mkdir -p /data
    modprobe ext4 2>/dev/null || true
    if [ -b /dev/vdb ]; then
      if ! mount -t ext4 -o noatime /dev/vdb /data 2>/dev/null; then
        if command -v mkfs.ext4 >/dev/null 2>&1; then
          mkfs.ext4 -F -L CEDRYU_DATA /dev/vdb >>"$LOG" 2>&1 || true
          mount -t ext4 -o noatime /dev/vdb /data >>"$LOG" 2>&1 || true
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
chmod 0755 "$OVL/etc/init.d/S15cedryu-storage"

# 7. 交叉編譯原生 Wayland 頂部三島浮動狀態列 cedryu-island-bar
BAR_DIR="$IND/c/cedryu-island-bar"
mkdir -p "$BAR_DIR"
XDG_XML="$SYSROOT/usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml"
LAYER_XML="$(find "$BR/output/build/labwc-"* "$BR/output/build/wlroots-"* -name 'wlr-layer-shell-unstable-v1.xml' 2>/dev/null | head -n1)"

if [ -n "$LAYER_XML" ] && [ -f "$XDG_XML" ]; then
  "$SCANNER" client-header "$XDG_XML" "$BAR_DIR/xdg-shell-client-protocol.h"
  "$SCANNER" private-code  "$XDG_XML" "$BAR_DIR/xdg-shell-client-protocol.c"
  "$SCANNER" client-header "$LAYER_XML" "$BAR_DIR/wlr-layer-shell-unstable-v1-client-protocol.h"
  "$SCANNER" private-code  "$LAYER_XML" "$BAR_DIR/wlr-layer-shell-unstable-v1-client-protocol.c"

  cat > "$BAR_DIR/cedryu-island-bar.c" <<'CEOF'
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <cairo/cairo.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <netinet/in.h>
#include <pango/pangocairo.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>

#include "wlr-layer-shell-unstable-v1-client-protocol.h"

#define BAR_HEIGHT 44
#define ISLAND_Y 8.0
#define ISLAND_H 30.0
#define ISLAND_R 12.0
#define BAR_MARGIN 14.0
#define BTN_LEFT 0x110

typedef enum { ACT_NONE = 0, ACT_PANEL, ACT_LAUNCHER, ACT_TERM, ACT_POWER } ActionId;
typedef struct { double x, y, w, h; ActionId action; } Hitbox;
typedef struct { uint64_t total; uint64_t idle; } CpuSample;

typedef struct {
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_compositor *compositor;
    struct wl_shm *shm;
    struct zwlr_layer_shell_v1 *layer_shell;
    struct wl_seat *seat;
    struct wl_pointer *pointer;
    struct wl_surface *surface;
    struct zwlr_layer_surface_v1 *layer_surface;
    int width, height;
    bool configured, running, needs_redraw;
    double ptr_x, ptr_y;
    bool ptr_inside;
    ActionId hovered;
    Hitbox hits[8];
    int hit_count;
    CpuSample prev_cpu;
    int cpu_pct;
} BarState;

static void spawn_cmd(const char *cmd) {
    pid_t pid = fork();
    if (pid == 0) {
        setsid();
        int fd = open("/dev/null", O_RDWR);
        if (fd >= 0) {
            dup2(fd, STDIN_FILENO); dup2(fd, STDOUT_FILENO); dup2(fd, STDERR_FILENO);
            if (fd > 2) close(fd);
        }
        execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
        _exit(127);
    }
}

static void trigger_action(ActionId act) {
    switch (act) {
    case ACT_PANEL:
        spawn_cmd("pkill -f '/usr/bin/cedryu-panel' 2>/dev/null; exec foot --app-id=cedryu-panel -T 'Cedryu Control Center' /usr/bin/cedryu-panel");
        break;
    case ACT_LAUNCHER:
        spawn_cmd("exec /usr/bin/cedryu-launcher");
        break;
    case ACT_TERM:
        spawn_cmd("exec foot");
        break;
    case ACT_POWER:
        spawn_cmd("pkill -f '/usr/bin/cedryu-panel' 2>/dev/null; exec foot --app-id=cedryu-panel -T 'Cedryu Power' /usr/bin/cedryu-panel --power");
        break;
    default: break;
    }
}

static CpuSample read_cpu(void) {
    CpuSample s = {0, 0};
    FILE *f = fopen("/proc/stat", "r");
    if (!f) return s;
    char line[256];
    if (fgets(line, sizeof(line), f)) {
        unsigned long long u=0,n=0,sy=0,id=0,io=0,irq=0,sirq=0,st=0;
        if (sscanf(line, "cpu %llu %llu %llu %llu %llu %llu %llu %llu",
                   &u,&n,&sy,&id,&io,&irq,&sirq,&st) >= 4) {
            s.total = u+n+sy+id+io+irq+sirq+st;
            s.idle = id+io;
        }
    }
    fclose(f);
    return s;
}

static void read_mem(unsigned long *used_mb, bool *has_zram) {
    *used_mb = 0; *has_zram = false;
    FILE *f = fopen("/proc/meminfo", "r");
    if (!f) return;
    unsigned long mt=0, ma=0, st=0, val=0;
    char key[64];
    while (fscanf(f, "%63s %lu %*[^\n]", key, &val) == 2) {
        if (strcmp(key, "MemTotal:") == 0) mt = val;
        else if (strcmp(key, "MemAvailable:") == 0) ma = val;
        else if (strcmp(key, "SwapTotal:") == 0) st = val;
    }
    fclose(f);
    if (mt > ma) *used_mb = (mt - ma) / 1024;
    *has_zram = (st > 0);
}

static void read_storage(const char **label, double *r, double *g, double *b) {
    bool root_ro = false, data_rw = false;
    FILE *f = fopen("/proc/mounts", "r");
    if (f) {
        char dev[128], mnt[128], fs[64], opts[256];
        while (fscanf(f, "%127s %127s %63s %255s %*d %*d\n", dev, mnt, fs, opts) == 4) {
            if (strcmp(mnt, "/") == 0 && strcmp(fs, "erofs") == 0 &&
                (strncmp(opts, "ro", 2) == 0 || strstr(opts, ",ro"))) root_ro = true;
            if (strcmp(mnt, "/data") == 0 &&
                (strncmp(opts, "rw", 2) == 0 || strstr(opts, ",rw"))) data_rw = true;
        }
        fclose(f);
    }
    if (root_ro && data_rw) { *label = "EROFS·DATA"; *r = 0.431; *g = 0.906; *b = 0.718; }
    else if (root_ro)       { *label = "EROFS·TMP";  *r = 0.961; *g = 0.620; *b = 0.043; }
    else                    { *label = "ROOT";       *r = 0.957; *g = 0.247; *b = 0.369; }
}

static bool detect_ipv4(char *out, size_t out_sz) {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return false;
    struct sockaddr_in dst;
    memset(&dst, 0, sizeof(dst));
    dst.sin_family = AF_INET; dst.sin_port = htons(53);
    inet_pton(AF_INET, "1.1.1.1", &dst.sin_addr);
    if (connect(fd, (struct sockaddr *)&dst, sizeof(dst)) != 0) {
        inet_pton(AF_INET, "10.0.2.2", &dst.sin_addr);
        if (connect(fd, (struct sockaddr *)&dst, sizeof(dst)) != 0) { close(fd); return false; }
    }
    struct sockaddr_in local;
    socklen_t len = sizeof(local);
    bool ok = false;
    if (getsockname(fd, (struct sockaddr *)&local, &len) == 0 &&
        inet_ntop(AF_INET, &local.sin_addr, out, (socklen_t)out_sz) &&
        strcmp(out, "0.0.0.0") != 0 && strncmp(out, "127.", 4) != 0) ok = true;
    close(fd);
    return ok;
}

static void format_taipei_clock(char *buf, size_t sz) {
    time_t now = time(NULL) + 8 * 3600;
    struct tm tv;
    gmtime_r(&now, &tv);
    static const char *wdays[7] = {"週日", "週一", "週二", "週三", "週四", "週五", "週六"};
    int wd = (tv.tm_wday >= 0 && tv.tm_wday < 7) ? tv.tm_wday : 0;
    snprintf(buf, sz, "%02d/%02d %s  %02d:%02d",
             tv.tm_mon + 1, tv.tm_mday, wdays[wd], tv.tm_hour, tv.tm_min);
}

static void rounded_rect(cairo_t *cr, double x, double y, double w, double h, double r) {
    if (r > h / 2.0) r = h / 2.0;
    if (r > w / 2.0) r = w / 2.0;
    const double pi = 3.14159265358979323846;
    cairo_new_sub_path(cr);
    cairo_arc(cr, x + w - r, y + r, r, -pi / 2.0, 0.0);
    cairo_arc(cr, x + w - r, y + h - r, r, 0.0, pi / 2.0);
    cairo_arc(cr, x + r, y + h - r, r, pi / 2.0, pi);
    cairo_arc(cr, x + r, y + r, r, pi, 3.0 * pi / 2.0);
    cairo_close_path(cr);
}

static void draw_island_bg(cairo_t *cr, double x, double y, double w, double h, bool accent) {
    rounded_rect(cr, x, y, w, h, ISLAND_R);
    cairo_set_source_rgba(cr, 0.075, 0.125, 0.180, 0.94);
    cairo_fill_preserve(cr);
    if (accent) cairo_set_source_rgba(cr, 0.220, 0.741, 0.973, 0.70);
    else        cairo_set_source_rgba(cr, 0.118, 0.161, 0.231, 0.95);
    cairo_set_line_width(cr, 1.0);
    cairo_stroke(cr);
}

static void measure_text(PangoLayout *layout, const char *text, double *w, double *h) {
    int iw = 0, ih = 0;
    pango_layout_set_text(layout, text, -1);
    pango_layout_get_pixel_size(layout, &iw, &ih);
    *w = (double)iw; *h = (double)ih;
}

static void draw_text(cairo_t *cr, PangoLayout *layout, const char *text,
                      double x, double cy, double r, double g, double b) {
    double tw = 0, th = 0;
    measure_text(layout, text, &tw, &th);
    cairo_set_source_rgb(cr, r, g, b);
    cairo_move_to(cr, x, cy - th / 2.0);
    pango_cairo_show_layout(cr, layout);
}

static void add_hitbox(BarState *st, double x, double y, double w, double h, ActionId act) {
    if (st->hit_count < 8) st->hits[st->hit_count++] = (Hitbox){x, y, w, h, act};
}

static void buf_release(void *data, struct wl_buffer *buf) { (void)data; wl_buffer_destroy(buf); }
static const struct wl_buffer_listener buf_listener = { .release = buf_release };

static void draw_bar(BarState *st) {
    if (!st->configured || st->width <= 0 || st->height <= 0 || !st->shm) return;
    int w = st->width, h = st->height, stride = w * 4;
    size_t size = (size_t)stride * (size_t)h;
    int fd = memfd_create("cedryu-island-bar", MFD_CLOEXEC);
    if (fd < 0) return;
    if (ftruncate(fd, (off_t)size) < 0) { close(fd); return; }
    void *data = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (data == MAP_FAILED) { close(fd); return; }

    cairo_surface_t *csurf = cairo_image_surface_create_for_data(
        (unsigned char *)data, CAIRO_FORMAT_ARGB32, w, h, stride);
    cairo_t *cr = cairo_create(csurf);
    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
    cairo_set_source_rgba(cr, 0.0, 0.0, 0.0, 0.0);
    cairo_paint(cr);
    cairo_set_operator(cr, CAIRO_OPERATOR_OVER);

    PangoLayout *layout = pango_cairo_create_layout(cr);
    PangoFontDescription *font = pango_font_description_from_string("TASA Orbiter, WenQuanYi Micro Hei, DejaVu Sans 9.5");
    pango_layout_set_font_description(layout, font);

    st->hit_count = 0;
    double cy = ISLAND_Y + ISLAND_H / 2.0;

    /* Left Island */
    const char *s_brand = "◆ Cedryu", *s_launch = "啟動", *s_term = "終端";
    double wb, wl, wt, tmp;
    measure_text(layout, s_brand, &wb, &tmp);
    measure_text(layout, s_launch, &wl, &tmp);
    measure_text(layout, s_term, &wt, &tmp);
    double pad = 12.0, gap = 14.0;
    double left_w = pad + wb + gap + wl + gap + wt + pad;
    double left_x = BAR_MARGIN;
    draw_island_bg(cr, left_x, ISLAND_Y, left_w, ISLAND_H, st->hovered == ACT_PANEL);

    double cx = left_x + pad;
    if (st->hovered == ACT_PANEL) {
        rounded_rect(cr, cx - 6, ISLAND_Y + 4, wb + 12, ISLAND_H - 8, 8);
        cairo_set_source_rgba(cr, 0.059, 0.161, 0.133, 0.95); cairo_fill(cr);
    }
    draw_text(cr, layout, s_brand, cx, cy, 0.063, 0.725, 0.506);
    add_hitbox(st, cx - 6, ISLAND_Y, wb + 12, ISLAND_H, ACT_PANEL);
    cx += wb + gap;

    if (st->hovered == ACT_LAUNCHER) {
        rounded_rect(cr, cx - 6, ISLAND_Y + 4, wl + 12, ISLAND_H - 8, 8);
        cairo_set_source_rgba(cr, 0.118, 0.161, 0.231, 0.95); cairo_fill(cr);
    }
    draw_text(cr, layout, s_launch, cx, cy, 0.945, 0.961, 0.976);
    add_hitbox(st, cx - 6, ISLAND_Y, wl + 12, ISLAND_H, ACT_LAUNCHER);
    cx += wl + gap;

    if (st->hovered == ACT_TERM) {
        rounded_rect(cr, cx - 6, ISLAND_Y + 4, wt + 12, ISLAND_H - 8, 8);
        cairo_set_source_rgba(cr, 0.118, 0.161, 0.231, 0.95); cairo_fill(cr);
    }
    draw_text(cr, layout, s_term, cx, cy, 0.796, 0.835, 0.882);
    add_hitbox(st, cx - 6, ISLAND_Y, wt + 12, ISLAND_H, ACT_TERM);

    /* Center Island */
    char clock_buf[64];
    format_taipei_clock(clock_buf, sizeof(clock_buf));
    double wc;
    measure_text(layout, clock_buf, &wc, &tmp);
    double mid_w = wc + 28.0;
    double mid_x = ((double)w - mid_w) / 2.0;
    if (mid_x > left_x + left_w + 10.0) {
        draw_island_bg(cr, mid_x, ISLAND_Y, mid_w, ISLAND_H, false);
        draw_text(cr, layout, clock_buf, mid_x + 14.0, cy, 0.945, 0.961, 0.976);
    }

    /* Right Island */
    const char *stor_lbl = NULL;
    double sr = 0, sg = 0, sb = 0;
    read_storage(&stor_lbl, &sr, &sg, &sb);
    unsigned long used_mb = 0; bool has_zram = false;
    read_mem(&used_mb, &has_zram);
    char sys_buf[64];
    snprintf(sys_buf, sizeof(sys_buf), "CPU %d%%  RAM %luM%s", st->cpu_pct, used_mb, has_zram ? "+Z" : "");
    char ip_buf[64];
    bool online = detect_ipv4(ip_buf, sizeof(ip_buf));
    if (!online) snprintf(ip_buf, sizeof(ip_buf), "offline");
    const char *s_pwr = "⏻", *s_sep = "·";
    double ws, wsys, wip, wpwr, wsep;
    measure_text(layout, stor_lbl, &ws, &tmp);
    measure_text(layout, sys_buf, &wsys, &tmp);
    measure_text(layout, ip_buf, &wip, &tmp);
    measure_text(layout, s_pwr, &wpwr, &tmp);
    measure_text(layout, s_sep, &wsep, &tmp);

    double sg2 = 10.0;
    double right_w = pad + ws + sg2 + wsep + sg2 + wsys + sg2 + wsep + sg2 + wip + sg2 + wsep + sg2 + wpwr + pad;
    double right_x = (double)w - BAR_MARGIN - right_w;
    if (right_x < left_x + left_w + 8.0) right_x = left_x + left_w + 8.0;
    draw_island_bg(cr, right_x, ISLAND_Y, right_w, ISLAND_H, st->hovered == ACT_POWER);

    double rx = right_x + pad;
    draw_text(cr, layout, stor_lbl, rx, cy, sr, sg, sb);
    add_hitbox(st, rx - 4, ISLAND_Y, ws + 8, ISLAND_H, ACT_PANEL);
    rx += ws + sg2; draw_text(cr, layout, s_sep, rx, cy, 0.278, 0.333, 0.412); rx += wsep + sg2;

    draw_text(cr, layout, sys_buf, rx, cy, 0.796, 0.835, 0.882);
    add_hitbox(st, rx - 4, ISLAND_Y, wsys + 8, ISLAND_H, ACT_PANEL);
    rx += wsys + sg2; draw_text(cr, layout, s_sep, rx, cy, 0.278, 0.333, 0.412); rx += wsep + sg2;

    if (online) draw_text(cr, layout, ip_buf, rx, cy, 0.220, 0.741, 0.973);
    else        draw_text(cr, layout, ip_buf, rx, cy, 0.957, 0.247, 0.369);
    add_hitbox(st, rx - 4, ISLAND_Y, wip + 8, ISLAND_H, ACT_PANEL);
    rx += wip + sg2; draw_text(cr, layout, s_sep, rx, cy, 0.278, 0.333, 0.412); rx += wsep + sg2;

    if (st->hovered == ACT_POWER) {
        rounded_rect(cr, rx - 6, ISLAND_Y + 4, wpwr + 12, ISLAND_H - 8, 8);
        cairo_set_source_rgba(cr, 0.957, 0.247, 0.369, 0.85); cairo_fill(cr);
        draw_text(cr, layout, s_pwr, rx, cy, 0.945, 0.961, 0.976);
    } else {
        draw_text(cr, layout, s_pwr, rx, cy, 0.957, 0.247, 0.369);
    }
    add_hitbox(st, rx - 6, ISLAND_Y, wpwr + 12, ISLAND_H, ACT_POWER);

    pango_font_description_free(font);
    g_object_unref(layout);
    cairo_destroy(cr);
    cairo_surface_destroy(csurf);
    munmap(data, size);

    struct wl_shm_pool *pool = wl_shm_create_pool(st->shm, fd, (int32_t)size);
    struct wl_buffer *buf = wl_shm_pool_create_buffer(pool, 0, w, h, stride, WL_SHM_FORMAT_ARGB8888);
    wl_shm_pool_destroy(pool);
    close(fd);

    wl_buffer_add_listener(buf, &buf_listener, NULL);
    wl_surface_attach(st->surface, buf, 0, 0);
    wl_surface_damage(st->surface, 0, 0, w, h);
    wl_surface_commit(st->surface);
    st->needs_redraw = false;
}

static ActionId hit_test(BarState *st, double x, double y) {
    for (int i = 0; i < st->hit_count; i++) {
        Hitbox *hb = &st->hits[i];
        if (x >= hb->x && x <= hb->x + hb->w && y >= hb->y && y <= hb->y + hb->h) return hb->action;
    }
    return ACT_NONE;
}

static void ptr_enter(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf, wl_fixed_t sx, wl_fixed_t sy) {
    (void)p; (void)s; (void)sf; BarState *st = d;
    st->ptr_inside = true; st->ptr_x = wl_fixed_to_double(sx); st->ptr_y = wl_fixed_to_double(sy);
    ActionId h = hit_test(st, st->ptr_x, st->ptr_y);
    if (h != st->hovered) { st->hovered = h; st->needs_redraw = true; }
}
static void ptr_leave(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf) {
    (void)p; (void)s; (void)sf; BarState *st = d;
    st->ptr_inside = false;
    if (st->hovered != ACT_NONE) { st->hovered = ACT_NONE; st->needs_redraw = true; }
}
static void ptr_motion(void *d, struct wl_pointer *p, uint32_t t, wl_fixed_t sx, wl_fixed_t sy) {
    (void)p; (void)t; BarState *st = d;
    st->ptr_x = wl_fixed_to_double(sx); st->ptr_y = wl_fixed_to_double(sy);
    ActionId h = hit_test(st, st->ptr_x, st->ptr_y);
    if (h != st->hovered) { st->hovered = h; st->needs_redraw = true; }
}
static void ptr_button(void *d, struct wl_pointer *p, uint32_t s, uint32_t t, uint32_t btn, uint32_t state) {
    (void)p; (void)s; (void)t; BarState *st = d;
    if (btn == BTN_LEFT && state == WL_POINTER_BUTTON_STATE_PRESSED) {
        ActionId act = hit_test(st, st->ptr_x, st->ptr_y);
        if (act != ACT_NONE) trigger_action(act);
    }
}
static void ptr_axis(void *d, struct wl_pointer *p, uint32_t t, uint32_t a, wl_fixed_t v) {
    (void)d; (void)p; (void)t; (void)a; (void)v;
}
static const struct wl_pointer_listener pointer_listener = {
    .enter = ptr_enter, .leave = ptr_leave, .motion = ptr_motion, .button = ptr_button, .axis = ptr_axis
};

static void seat_caps(void *d, struct wl_seat *seat, uint32_t caps) {
    BarState *st = d;
    if ((caps & WL_SEAT_CAPABILITY_POINTER) && !st->pointer) {
        st->pointer = wl_seat_get_pointer(seat);
        wl_pointer_add_listener(st->pointer, &pointer_listener, st);
    }
}
static void seat_name(void *d, struct wl_seat *s, const char *n) { (void)d; (void)s; (void)n; }
static const struct wl_seat_listener seat_listener = { .capabilities = seat_caps, .name = seat_name };

static void layer_configure(void *d, struct zwlr_layer_surface_v1 *surf, uint32_t serial, uint32_t w, uint32_t h) {
    BarState *st = d;
    zwlr_layer_surface_v1_ack_configure(surf, serial);
    st->width = (int)w; st->height = h > 0 ? (int)h : BAR_HEIGHT;
    st->configured = true; st->needs_redraw = true;
}
static void layer_closed(void *d, struct zwlr_layer_surface_v1 *s) { (void)s; ((BarState *)d)->running = false; }
static const struct zwlr_layer_surface_v1_listener layer_listener = {
    .configure = layer_configure, .closed = layer_closed
};

static void reg_global(void *d, struct wl_registry *reg, uint32_t name, const char *iface, uint32_t ver) {
    BarState *st = d;
    if (strcmp(iface, wl_compositor_interface.name) == 0)
        st->compositor = wl_registry_bind(reg, name, &wl_compositor_interface, ver < 4 ? ver : 4);
    else if (strcmp(iface, wl_shm_interface.name) == 0)
        st->shm = wl_registry_bind(reg, name, &wl_shm_interface, 1);
    else if (strcmp(iface, zwlr_layer_shell_v1_interface.name) == 0)
        st->layer_shell = wl_registry_bind(reg, name, &zwlr_layer_shell_v1_interface, 1);
    else if (strcmp(iface, wl_seat_interface.name) == 0) {
        st->seat = wl_registry_bind(reg, name, &wl_seat_interface, ver < 4 ? ver : 4);
        wl_seat_add_listener(st->seat, &seat_listener, st);
    }
}
static void reg_remove(void *d, struct wl_registry *r, uint32_t n) { (void)d; (void)r; (void)n; }
static const struct wl_registry_listener reg_listener = { .global = reg_global, .global_remove = reg_remove };

int main(void) {
    signal(SIGCHLD, SIG_IGN);
    BarState st; memset(&st, 0, sizeof(st)); st.running = true;
    st.display = wl_display_connect(NULL);
    if (!st.display) return 1;
    st.registry = wl_display_get_registry(st.display);
    wl_registry_add_listener(st.registry, &reg_listener, &st);
    wl_display_roundtrip(st.display);
    if (!st.compositor || !st.shm || !st.layer_shell) return 1;

    st.surface = wl_compositor_create_surface(st.compositor);
    st.layer_surface = zwlr_layer_shell_v1_get_layer_surface(
        st.layer_shell, st.surface, NULL, ZWLR_LAYER_SHELL_V1_LAYER_TOP, "cedryu-bar");
    zwlr_layer_surface_v1_set_size(st.layer_surface, 0, BAR_HEIGHT);
    zwlr_layer_surface_v1_set_anchor(st.layer_surface,
        ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT);
    zwlr_layer_surface_v1_set_exclusive_zone(st.layer_surface, BAR_HEIGHT);
    zwlr_layer_surface_v1_add_listener(st.layer_surface, &layer_listener, &st);
    wl_surface_commit(st.surface);

    st.prev_cpu = read_cpu();
    wl_display_roundtrip(st.display);
    int wl_fd = wl_display_get_fd(st.display);
    time_t last_tick = 0;

    while (st.running) {
        time_t now = time(NULL);
        if (now - last_tick >= 2) {
            CpuSample cur = read_cpu();
            uint64_t dt = cur.total > st.prev_cpu.total ? cur.total - st.prev_cpu.total : 0;
            uint64_t di = cur.idle > st.prev_cpu.idle ? cur.idle - st.prev_cpu.idle : 0;
            st.cpu_pct = (dt > 0 && dt >= di) ? (int)(((dt - di) * 100) / dt) : 0;
            st.prev_cpu = cur; last_tick = now; st.needs_redraw = true;
        }
        if (st.needs_redraw && st.configured) draw_bar(&st);
        while (wl_display_prepare_read(st.display) != 0) wl_display_dispatch_pending(st.display);
        wl_display_flush(st.display);
        struct pollfd pfd = { .fd = wl_fd, .events = POLLIN };
        if (poll(&pfd, 1, 1000) > 0) {
            wl_display_read_events(st.display);
            wl_display_dispatch_pending(st.display);
        } else {
            wl_display_cancel_read(st.display);
        }
    }
    wl_display_disconnect(st.display);
    return 0;
}
CEOF

  CFLAGS="$(PKG_CONFIG_SYSROOT_DIR="$SYSROOT" PKG_CONFIG_LIBDIR="$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig" "$PKGCONF" --cflags wayland-client cairo pangocairo)"
  LIBS="$(PKG_CONFIG_SYSROOT_DIR="$SYSROOT" PKG_CONFIG_LIBDIR="$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig" "$PKGCONF" --libs wayland-client cairo pangocairo)"
  "$CC_TARGET" -O2 -std=c11 -I"$BAR_DIR" $CFLAGS \
    "$BAR_DIR/cedryu-island-bar.c" \
    "$BAR_DIR/wlr-layer-shell-unstable-v1-client-protocol.c" \
    "$BAR_DIR/xdg-shell-client-protocol.c" \
    $LIBS -lm -o "$OVL/usr/bin/cedryu-island-bar"
  "$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip" "$OVL/usr/bin/cedryu-island-bar"
  ls -lh "$OVL/usr/bin/cedryu-island-bar"
else
  echo "WARN: 找不到 wlr-layer-shell XML，略過編譯 cedryu-island-bar"
fi

# 8. 重新打包 rootfs.erofs 並另存 Obsidian labwc 快照
cd "$BR"
rm -f "$BR/output/build/locales.nopurge"
make BR2_EXTERNAL="$EXT"
ls -lh "$BR/output/images/rootfs.erofs"
ls -la "$BR/output/target/usr/lib/locale/" 2>&1 || true
fsck.erofs "$BR/output/images/rootfs.erofs" && echo "CEDRYU OBSIDIAN LABWC OK"
mkdir -p "$IND/releases/v0.2.0-obsidian-labwc"
cp -f "$BR/output/images/rootfs.erofs" "$IND/releases/v0.2.0-obsidian-labwc/"
