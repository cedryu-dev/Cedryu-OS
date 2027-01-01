#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH

IND="$HOME/dev/cedryu-independent"
OVL="$IND/overlay"
BR="$IND/buildroot"
EXT="$IND/br2-external"
REL="$IND/releases/v0.2.0-obsidian-labwc"
THEME_DIR="$OVL/usr/share/themes/Cedryu-Aura/openbox-3"
BAR_DIR="$IND/c/cedryu-shell-bar"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
SCANNER="$BR/output/host/bin/wayland-scanner"
PKGCONF="$BR/output/host/bin/pkgconf"

mkdir -p "$THEME_DIR" "$BAR_DIR" "$OVL/usr/share/backgrounds" "$OVL/etc/xdg/labwc" "$OVL/etc/xdg/foot" "$OVL/usr/bin"

# 1. 生成 Windows 11 Bloom x macOS Sequoia 流光桌布 (1280x800) 與 4x 抗鋸齒紅黃綠圓形視窗按鈕
python3 - "$OVL/usr/share/backgrounds/cedryu-bloom.png" "$THEME_DIR" <<'PYEOF'
import sys, os, math, zlib, struct

wp_path, theme_dir = sys.argv[1], sys.argv[2]

def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

# A. 1280x800 Luminous Bloom & Sequoia Mesh Wallpaper
w, h = 1280, 800
bayer = ((0, 8, 2, 10), (12, 4, 14, 6), (3, 11, 1, 9), (15, 7, 13, 5))
sin_x1 = [math.sin(x / w * 4.2 + 0.5) for x in range(w)]
sin_x2 = [math.sin(x / w * 3.1 - 1.1) for x in range(w)]
sin_x3 = [math.cos(x / w * 2.6 + 0.8) for x in range(w)]
rows = []
for y in range(h):
    ny = y / h
    by = bayer[y & 3]
    row = bytearray(1 + w * 3)
    br, bg, bb = 9.0 + 9.0 * ny, 13.0 + 13.0 * ny, 26.0 + 24.0 * ny
    dy1_sq = ((ny - 0.36) * 1.45) ** 2
    dy2_sq = ((ny - 0.62) * 1.35) ** 2
    dy3_sq = ((ny - 0.25) * 1.65) ** 2
    idx = 1
    for x in range(w):
        nx = x / w
        o1 = (1.0 / (1.0 + ((nx - 0.58) ** 2 + dy1_sq) * 5.2)) ** 2
        o2 = (1.0 / (1.0 + ((nx - 0.34) ** 2 + dy2_sq) * 4.8)) ** 2
        o3 = (1.0 / (1.0 + ((nx - 0.78) ** 2 + dy3_sq) * 7.5)) ** 2
        ef = 4.0 * nx * (1.0 - nx)
        wave1 = 0.50 + 0.14 * sin_x1[x] + 0.05 * sin_x3[x]
        rib1 = ((1.0 / (1.0 + ((ny - wave1) * 6.5) ** 2 * 2.2)) ** 2) * ef
        wave2 = 0.56 + 0.11 * sin_x2[x] - 0.04 * sin_x1[x]
        rib2 = ((1.0 / (1.0 + ((ny - wave2) * 8.0) ** 2 * 2.6)) ** 2) * ef
        spec = (1.0 / (1.0 + ((ny - (wave1 - 0.015)) * 38.0) ** 2)) * ef * 0.45
        d = (by[x & 3] - 7.5) * 0.09
        r = int(br + 22.0*o1 + 78.0*o2 + 12.0*o3 + 38.0*rib1 + 88.0*rib2 + 75.0*spec + d)
        g = int(bg + 118.0*o1 + 52.0*o2 + 92.0*o3 + 118.0*rib1 + 74.0*rib2 + 110.0*spec + d)
        b = int(bb + 158.0*o1 + 156.0*o2 + 86.0*o3 + 148.0*rib1 + 152.0*rib2 + 135.0*spec + d)
        row[idx]     = 0 if r < 0 else (255 if r > 255 else r)
        row[idx + 1] = 0 if g < 0 else (255 if g > 255 else g)
        row[idx + 2] = 0 if b < 0 else (255 if b > 255 else b)
        idx += 3
    rows.append(bytes(row))
comp = zlib.compress(b"".join(rows), 6)
ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
with open(wp_path, "wb") as f:
    f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", comp) + chunk(b"IEND", b""))
print("Generated wallpaper:", wp_path)

# B. 4x Supersampled macOS Traffic-Light Window Buttons
def make_btn(fname, rgb, glyph=None, size=24, radius=6.4):
    cx = cy = size / 2.0
    brows = []
    for y in range(size):
        row = bytearray(size * 4)
        for x in range(size):
            ar = ag = ab = aa = 0.0
            for sy in range(4):
                py = y + (sy + 0.5) / 4.0
                for sx in range(4):
                    px = x + (sx + 0.5) / 4.0
                    dx, dy = px - cx, py - cy
                    if math.hypot(dx, dy) <= radius:
                        hi = max(0.0, (-dy / radius) * 18.0)
                        cr, cg, cb = min(255.0, rgb[0]+hi), min(255.0, rgb[1]+hi), min(255.0, rgb[2]+hi)
                        hit = False
                        if glyph == "close":
                            hit = abs(dx) <= 2.9 and abs(dy) <= 2.9 and (abs(dx-dy) <= 0.72 or abs(dx+dy) <= 0.72)
                        elif glyph == "max":
                            hit = (abs(dx) <= 3.1 and abs(dy) <= 0.65) or (abs(dy) <= 3.1 and abs(dx) <= 0.65)
                        elif glyph == "min":
                            hit = abs(dx) <= 3.2 and abs(dy) <= 0.65
                        if hit:
                            cr, cg, cb = 28.0, 20.0, 24.0
                        ar += cr; ag += cg; ab += cb; aa += 255.0
            if aa > 0:
                cnt = aa / 255.0
                row[x*4]   = int(ar / cnt)
                row[x*4+1] = int(ag / cnt)
                row[x*4+2] = int(ab / cnt)
                row[x*4+3] = int(aa / 16.0)
        brows.append(b"\x00" + bytes(row))
    ihdr_b = struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)
    with open(os.path.join(theme_dir, fname), "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr_b) + chunk(b"IDAT", zlib.compress(b"".join(brows), 9)) + chunk(b"IEND", b""))

specs = [
    ("close-active.png",             (255, 95, 87),   None),
    ("close.png",                    (255, 95, 87),   None),
    ("close_hover-active.png",       (255, 112, 104), "close"),
    ("close-inactive.png",           (64, 76, 100),   None),
    ("close_hover-inactive.png",     (255, 112, 104), "close"),
    ("max-active.png",               (40, 200, 64),   None),
    ("max.png",                      (40, 200, 64),   None),
    ("max_hover-active.png",         (60, 215, 84),   "max"),
    ("max_toggled-active.png",       (40, 200, 64),   None),
    ("max_toggled_hover-active.png", (60, 215, 84),   "max"),
    ("max-inactive.png",             (64, 76, 100),   None),
    ("max_toggled-inactive.png",     (64, 76, 100),   None),
    ("max_hover-inactive.png",       (60, 215, 84),   "max"),
    ("iconify-active.png",           (254, 188, 46),  None),
    ("iconify.png",                  (254, 188, 46),  None),
    ("iconify_hover-active.png",     (255, 202, 72),  "min"),
    ("iconify-inactive.png",         (64, 76, 100),   None),
    ("iconify_hover-inactive.png",   (255, 202, 72),  "min"),
]
for fn, rgb, gl in specs:
    make_btn(fn, rgb, gl)
print(f"Generated {len(specs)} traffic-light buttons in {theme_dir}")
PYEOF

# 2. 部署 Cedryu-Aura 現代玻璃視窗主題（1px 微光細框 + 大範圍柔和陰影 + 置中標題）
cat > "$THEME_DIR/themerc" <<'EOF'
# Cedryu-Aura — macOS x Windows 11 x ChromeOS Fusion Theme

border.width: 1
padding.height: 8
padding.width: 12
window.titlebar.height: 34
window.button.width: 24
window.button.height: 24
window.button.spacing: 6

window.active.border.color: #3B4E6E
window.active.title.bg: flat solid
window.active.title.bg.color: #141B29
window.active.label.text.color: #F1F5F9
window.active.label.text.justify: center
window.active.button.unpressed.image.color: #CBD5E1
window.active.button.hover.bg.color: #141B29
window.active.shadow.size: 48
window.active.shadow.color: #00000068

window.inactive.border.color: #1E283B
window.inactive.title.bg: flat solid
window.inactive.title.bg.color: #101622
window.inactive.label.text.color: #64748B
window.inactive.button.unpressed.image.color: #475569
window.inactive.shadow.size: 28
window.inactive.shadow.color: #00000042

menu.width.min: 196
menu.width.max: 320
menu.border.width: 1
menu.border.color: #2D3D57
menu.items.bg: flat solid
menu.items.bg.color: #141B29
menu.items.text.color: #F1F5F9
menu.items.active.bg: flat solid
menu.items.active.bg.color: #1E334D
menu.items.active.text.color: #7DD3FC
menu.separator.width: 1
menu.separator.color: #233046

osd.bg: flat solid
osd.bg.color: #141B29
osd.border.width: 1
osd.border.color: #3B4E6E
osd.label.text.color: #F1F5F9
osd.window-switcher.width: 560
osd.window-switcher.padding: 14
osd.window-switcher.item.padding.y: 8
osd.window-switcher.item.active.border.width: 1
osd.window-switcher.item.active.border.color: #38BDF8

snapping.overlay.region.bg.enabled: yes
snapping.overlay.region.bg.color: #38BDF824
snapping.overlay.region.border.width: 1
snapping.overlay.region.border.color: #7DD3FC
EOF

# 3. 更新 rc.xml：切換 Cedryu-Aura、啟用視窗陰影、拿掉左側老舊 Openbox 選單方框
python3 - "$OVL/etc/xdg/labwc/rc.xml" <<'PYEOF'
import sys, xml.etree.ElementTree as ET
p = sys.argv[1]
txt = open(p, "r", encoding="utf-8").read()
txt = txt.replace("<name>Cedryu-Obsidian</name>", "<name>Cedryu-Aura</name>")
txt = txt.replace("<dropShadows>no</dropShadows>", "<dropShadows>yes</dropShadows>")
txt = txt.replace("<layout>menu:iconify,max,close</layout>", "<layout>:iconify,max,close</layout>")
txt = txt.replace("<layout>icon:iconify,max,close</layout>", "<layout>:iconify,max,close</layout>")
txt = txt.replace("<cornerRadius>12</cornerRadius>", "<cornerRadius>13</cornerRadius>")
open(p, "w", encoding="utf-8").write(txt)
ET.parse(p)
print("Updated & validated rc.xml OK")
PYEOF

# 4. 統一 foot 終端底色 (#141B29 + alpha 0.88) 與標題列無縫融合
FOOT_VER="$(awk -F= '/^FOOT_VERSION/ {gsub(/[ \t]/, "", $2); print $2}' "$BR/package/foot/foot.mk")"
if [ -n "$FOOT_VER" ] && [ "$(printf '1.18.0\n%s\n' "$FOOT_VER" | sort -V | head -n1)" = "1.18.0" ]; then
  FOOT_COLOR_SEC="colors-dark"
else
  FOOT_COLOR_SEC="colors"
fi

cat > "$OVL/etc/xdg/foot/foot.ini" <<EOF
font=JetBrains Mono:size=10.5,WenQuanYi Micro Hei:size=10.5
pad=24x18 center
initial-window-size-pixels=760x430

[cursor]
style=beam
blink=yes

[${FOOT_COLOR_SEC}]
alpha=0.88
background=141b29
foreground=eef2f9
regular0=1c2538
regular1=fb7185
regular2=34d399
regular3=fbbf24
regular4=38bdf8
regular5=a78bfa
regular6=2dd4bf
regular7=cbd5e1
bright0=526380
bright1=fda4af
bright2=6ee7b7
bright3=fcd34d
bright4=7dd3fc
bright5=c4b5fd
bright6=5eead4
bright7=f8fafc
EOF

# 5. 交叉編譯原生 Wayland 頂部微透選單列 + 底部懸浮玻璃 Dock (cedryu-shell-bar)
XDG_XML="$SYSROOT/usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml"
LAYER_XML="$(find "$BR/output/build/labwc-"* "$BR/output/build/wlroots-"* -name 'wlr-layer-shell-unstable-v1.xml' 2>/dev/null | head -n1)"

"$SCANNER" client-header "$XDG_XML" "$BAR_DIR/xdg-shell-client-protocol.h"
"$SCANNER" private-code  "$XDG_XML" "$BAR_DIR/xdg-shell-client-protocol.c"
"$SCANNER" client-header "$LAYER_XML" "$BAR_DIR/wlr-layer-shell-unstable-v1-client-protocol.h"
"$SCANNER" private-code  "$LAYER_XML" "$BAR_DIR/wlr-layer-shell-unstable-v1-client-protocol.c"

cat > "$BAR_DIR/cedryu-shell-bar.c" <<'CEOF'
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

#define TOP_BAR_H 30
#define DOCK_BAR_H 86
#define DOCK_EXCL_H 64
#define BTN_LEFT 0x110

typedef enum { MODE_TOP = 0, MODE_DOCK = 1 } BarMode;
typedef enum {
    ACT_NONE = 0, ACT_LAUNCHER, ACT_TERM, ACT_PANEL, ACT_MONITOR, ACT_FILES, ACT_POWER
} ActionId;
typedef struct { double x, y, w, h; ActionId action; } Hitbox;
typedef struct { uint64_t total; uint64_t idle; } CpuSample;

typedef struct {
    BarMode mode;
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
    ActionId hovered;
    Hitbox hits[12];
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
    case ACT_LAUNCHER:
        spawn_cmd("exec /usr/bin/cedryu-launcher");
        break;
    case ACT_TERM:
        spawn_cmd("exec foot -T 'Terminal'");
        break;
    case ACT_PANEL:
        spawn_cmd("pkill -f '/usr/bin/cedryu-panel' 2>/dev/null; exec foot --app-id=cedryu-panel -T 'Cedryu Control Center' /usr/bin/cedryu-panel");
        break;
    case ACT_MONITOR:
        spawn_cmd("exec foot -T 'System Monitor' sh -c 'top -d 1'");
        break;
    case ACT_FILES:
        spawn_cmd("exec foot -T 'Files (/data)' sh -c 'cd /data && ls -la --color=auto; export PS1=\"files \\$ \"; exec /bin/sh -i'");
        break;
    case ACT_POWER:
        spawn_cmd("pkill -f '/usr/bin/cedryu-panel' 2>/dev/null; exec foot --app-id=cedryu-panel -T 'Power & Session' /usr/bin/cedryu-panel --power");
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
            s.total = u+n+sy+id+io+irq+sirq+st; s.idle = id+io;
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
    snprintf(buf, sz, "%02d月%02d日 %s  %02d:%02d",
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

static void measure_text(PangoLayout *layout, const char *text, double *w, double *h) {
    int iw = 0, ih = 0;
    pango_layout_set_text(layout, text, -1);
    pango_layout_get_pixel_size(layout, &iw, &ih);
    *w = (double)iw; *h = (double)ih;
}

static void draw_text(cairo_t *cr, PangoLayout *layout, const char *text,
                      double x, double cy, double r, double g, double b, double a) {
    double tw = 0, th = 0;
    measure_text(layout, text, &tw, &th);
    cairo_set_source_rgba(cr, r, g, b, a);
    cairo_move_to(cr, x, cy - th / 2.0);
    pango_cairo_show_layout(cr, layout);
}

static void add_hitbox(BarState *st, double x, double y, double w, double h, ActionId act) {
    if (st->hit_count < 12) st->hits[st->hit_count++] = (Hitbox){x, y, w, h, act};
}

static void draw_squircle_icon(cairo_t *cr, double x, double y, double sz,
                               double r1, double g1, double b1,
                               double r2, double g2, double b2,
                               bool hovered, ActionId kind) {
    rounded_rect(cr, x, y + 2.5, sz, sz, 11.0);
    cairo_set_source_rgba(cr, 0.0, 0.0, 0.0, hovered ? 0.42 : 0.28);
    cairo_fill(cr);

    cairo_pattern_t *pat = cairo_pattern_create_linear(x, y, x + sz, y + sz);
    cairo_pattern_add_color_stop_rgba(pat, 0.0, r1, g1, b1, 1.0);
    cairo_pattern_add_color_stop_rgba(pat, 1.0, r2, g2, b2, 1.0);
    rounded_rect(cr, x, y, sz, sz, 11.0);
    cairo_set_source(cr, pat);
    cairo_fill(cr);
    cairo_pattern_destroy(pat);

    rounded_rect(cr, x + 0.6, y + 0.6, sz - 1.2, sz - 1.2, 10.5);
    cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, hovered ? 0.40 : 0.22);
    cairo_set_line_width(cr, 1.0);
    cairo_stroke(cr);

    double cx = x + sz / 2.0, cy = y + sz / 2.0;
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND);
    cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND);

    if (kind == ACT_LAUNCHER) {
        double g = 2.6, box = 6.8;
        cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.96);
        rounded_rect(cr, cx - g/2 - box, cy - g/2 - box, box, box, 2.0); cairo_fill(cr);
        rounded_rect(cr, cx + g/2,       cy - g/2 - box, box, box, 2.0); cairo_fill(cr);
        rounded_rect(cr, cx - g/2 - box, cy + g/2,       box, box, 2.0); cairo_fill(cr);
        rounded_rect(cr, cx + g/2,       cy + g/2,       box, box, 2.0); cairo_fill(cr);
    } else if (kind == ACT_TERM) {
        cairo_set_line_width(cr, 2.3);
        cairo_set_source_rgba(cr, 0.431, 0.906, 0.718, 1.0);
        cairo_move_to(cr, cx - 8.5, cy - 5.0);
        cairo_line_to(cr, cx - 2.5, cy);
        cairo_line_to(cr, cx - 8.5, cy + 5.0);
        cairo_stroke(cr);
        cairo_set_source_rgba(cr, 0.945, 0.961, 0.976, 0.95);
        cairo_move_to(cr, cx + 0.5, cy + 5.0);
        cairo_line_to(cr, cx + 8.5, cy + 5.0);
        cairo_stroke(cr);
    } else if (kind == ACT_PANEL) {
        cairo_set_line_width(cr, 2.1);
        cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.92);
        cairo_move_to(cr, cx - 9.0, cy - 4.5); cairo_line_to(cr, cx + 9.0, cy - 4.5); cairo_stroke(cr);
        cairo_move_to(cr, cx - 9.0, cy + 4.5); cairo_line_to(cr, cx + 9.0, cy + 4.5); cairo_stroke(cr);
        cairo_arc(cr, cx - 3.5, cy - 4.5, 3.0, 0, 6.283185); cairo_fill(cr);
        cairo_arc(cr, cx + 4.0, cy + 4.5, 3.0, 0, 6.283185); cairo_fill(cr);
    } else if (kind == ACT_MONITOR) {
        cairo_set_line_width(cr, 2.2);
        cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.96);
        cairo_move_to(cr, cx - 10.5, cy + 1.0);
        cairo_line_to(cr, cx - 5.5,  cy + 1.0);
        cairo_line_to(cr, cx - 2.5,  cy - 7.0);
        cairo_line_to(cr, cx + 2.5,  cy + 7.5);
        cairo_line_to(cr, cx + 5.5,  cy - 1.0);
        cairo_line_to(cr, cx + 10.5, cy - 1.0);
        cairo_stroke(cr);
    } else if (kind == ACT_FILES) {
        cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.94);
        rounded_rect(cr, cx - 9.5, cy - 7.0, 8.5, 4.5, 1.8); cairo_fill(cr);
        rounded_rect(cr, cx - 9.5, cy - 4.2, 19.0, 12.2, 2.6); cairo_fill(cr);
    } else if (kind == ACT_POWER) {
        cairo_set_line_width(cr, 2.3);
        cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.96);
        cairo_new_sub_path(cr);
        cairo_arc(cr, cx, cy + 0.8, 7.2, -0.95, 4.09);
        cairo_stroke(cr);
        cairo_move_to(cr, cx, cy - 8.2);
        cairo_line_to(cr, cx, cy - 0.5);
        cairo_stroke(cr);
    }
}

static void draw_top_bar(BarState *st, cairo_t *cr, PangoLayout *layout) {
    int w = st->width, h = st->height;
    double cy = h / 2.0;

    cairo_set_source_rgba(cr, 0.055, 0.075, 0.122, 0.72);
    cairo_rectangle(cr, 0, 0, w, h);
    cairo_fill(cr);

    cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.09);
    cairo_set_line_width(cr, 1.0);
    cairo_move_to(cr, 0, h - 0.5);
    cairo_line_to(cr, w, h - 0.5);
    cairo_stroke(cr);

    const char *s_brand = "◆  Cedryu", *s_apps = "應用程式", *s_term = "終端機";
    double wb, wa, wt, tmp;
    measure_text(layout, s_brand, &wb, &tmp);
    measure_text(layout, s_apps,  &wa, &tmp);
    measure_text(layout, s_term,  &wt, &tmp);

    double x = 14.0;
    if (st->hovered == ACT_PANEL) {
        rounded_rect(cr, x - 6, 4, wb + 12, h - 8, 6);
        cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.11); cairo_fill(cr);
    }
    draw_text(cr, layout, s_brand, x, cy, 0.96, 0.98, 1.0, 0.96);
    add_hitbox(st, x - 6, 0, wb + 12, h, ACT_PANEL);
    x += wb + 20.0;

    if (st->hovered == ACT_LAUNCHER) {
        rounded_rect(cr, x - 6, 4, wa + 12, h - 8, 6);
        cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.10); cairo_fill(cr);
    }
    draw_text(cr, layout, s_apps, x, cy, 0.84, 0.88, 0.95, 0.88);
    add_hitbox(st, x - 6, 0, wa + 12, h, ACT_LAUNCHER);
    x += wa + 16.0;

    if (st->hovered == ACT_TERM) {
        rounded_rect(cr, x - 6, 4, wt + 12, h - 8, 6);
        cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.10); cairo_fill(cr);
    }
    draw_text(cr, layout, s_term, x, cy, 0.84, 0.88, 0.95, 0.88);
    add_hitbox(st, x - 6, 0, wt + 12, h, ACT_TERM);

    char clock_buf[64];
    format_taipei_clock(clock_buf, sizeof(clock_buf));
    double wc;
    measure_text(layout, clock_buf, &wc, &tmp);
    draw_text(cr, layout, clock_buf, ((double)w - wc) / 2.0, cy, 0.96, 0.98, 1.0, 0.96);

    unsigned long used_mb = 0; bool has_zram = false;
    read_mem(&used_mb, &has_zram);
    char ip_buf[64];
    bool online = detect_ipv4(ip_buf, sizeof(ip_buf));
    char status_buf[128];
    snprintf(status_buf, sizeof(status_buf), "%s  ·  CPU %d%%  ·  %luM%s",
             online ? ip_buf : "離線", st->cpu_pct, used_mb, has_zram ? "+Z" : "");

    double ws, wp;
    const char *s_pwr = "⏻";
    measure_text(layout, status_buf, &ws, &tmp);
    measure_text(layout, s_pwr, &wp, &tmp);

    double pill_w = ws + 26.0 + wp + 14.0;
    double pill_x = (double)w - pill_w - 10.0;
    rounded_rect(cr, pill_x, 4.0, pill_w, h - 8.0, 11.0);
    cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, (st->hovered == ACT_PANEL || st->hovered == ACT_POWER) ? 0.13 : 0.07);
    cairo_fill(cr);

    cairo_arc(cr, pill_x + 11.0, cy, 3.2, 0, 6.283185);
    if (online) cairo_set_source_rgba(cr, 0.18, 0.85, 0.56, 1.0);
    else        cairo_set_source_rgba(cr, 0.96, 0.30, 0.40, 1.0);
    cairo_fill(cr);

    draw_text(cr, layout, status_buf, pill_x + 20.0, cy, 0.88, 0.92, 0.98, 0.92);
    add_hitbox(st, pill_x, 0, ws + 24.0, h, ACT_PANEL);

    double px = pill_x + ws + 30.0;
    draw_text(cr, layout, s_pwr, px, cy, 0.98, 0.48, 0.54, 0.96);
    add_hitbox(st, px - 6.0, 0, wp + 14.0, h, ACT_POWER);
}

static void draw_dock_bar(BarState *st, cairo_t *cr, PangoLayout *layout) {
    int w = st->width, h = st->height;
    const double icon_sz = 40.0, icon_gap = 12.0, div_w = 14.0, pad_x = 14.0, dock_h = 54.0;
    const double dock_y = (double)h - dock_h - 8.0;
    const double dock_w = pad_x * 2 + icon_sz * 6 + icon_gap * 4 + div_w + icon_gap;
    const double dock_x = ((double)w - dock_w) / 2.0;

    struct wl_region *reg = wl_compositor_create_region(st->compositor);
    if (reg) {
        wl_region_add(reg, (int32_t)dock_x, (int32_t)dock_y, (int32_t)dock_w, (int32_t)dock_h);
        wl_surface_set_input_region(st->surface, reg);
        wl_region_destroy(reg);
    }

    for (int i = 3; i >= 1; i--) {
        double sp = i * 2.2;
        rounded_rect(cr, dock_x - sp, dock_y - sp * 0.4 + 3.0,
                     dock_w + sp * 2, dock_h + sp * 1.4, 18.0 + sp * 0.5);
        cairo_set_source_rgba(cr, 0.0, 0.0, 0.0, 0.14);
        cairo_fill(cr);
    }

    rounded_rect(cr, dock_x, dock_y, dock_w, dock_h, 18.0);
    cairo_set_source_rgba(cr, 0.075, 0.105, 0.165, 0.78);
    cairo_fill_preserve(cr);
    cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.17);
    cairo_set_line_width(cr, 1.0);
    cairo_stroke(cr);

    typedef struct { ActionId act; const char *tip; double r1,g1,b1,r2,g2,b2; } DockItem;
    static const DockItem items[6] = {
        { ACT_LAUNCHER, "應用程式啟動器", 0.055, 0.647, 0.914, 0.220, 0.741, 0.973 },
        { ACT_TERM,     "終端機 (Foot)",  0.118, 0.161, 0.231, 0.200, 0.255, 0.333 },
        { ACT_PANEL,    "Cedryu 控制中心", 0.020, 0.588, 0.412, 0.078, 0.722, 0.651 },
        { ACT_MONITOR,  "系統即時監控",   0.310, 0.275, 0.898, 0.545, 0.361, 0.965 },
        { ACT_FILES,    "持久檔案 (/data)", 0.851, 0.467, 0.024, 0.984, 0.749, 0.141 },
        { ACT_POWER,    "電源與工作階段", 0.882, 0.114, 0.282, 0.984, 0.443, 0.522 },
    };

    double ix = dock_x + pad_x;
    for (int i = 0; i < 6; i++) {
        if (i == 5) {
            double dx = ix + div_w / 2.0 - icon_gap / 2.0;
            cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.16);
            cairo_set_line_width(cr, 1.0);
            cairo_move_to(cr, dx, dock_y + 12.0);
            cairo_line_to(cr, dx, dock_y + dock_h - 12.0);
            cairo_stroke(cr);
            ix += div_w;
        }
        bool hov = (st->hovered == items[i].act);
        double iy = dock_y + (dock_h - icon_sz) / 2.0 - (hov ? 3.5 : 0.0);
        draw_squircle_icon(cr, ix, iy, icon_sz,
                           items[i].r1, items[i].g1, items[i].b1,
                           items[i].r2, items[i].g2, items[i].b2, hov, items[i].act);
        if (hov) {
            rounded_rect(cr, ix + icon_sz / 2.0 - 6.0, dock_y + dock_h - 4.5, 12.0, 2.5, 1.2);
            cairo_set_source_rgba(cr, 0.95, 0.98, 1.0, 0.90);
            cairo_fill(cr);

            double tw = 0, th = 0;
            measure_text(layout, items[i].tip, &tw, &th);
            double tip_w = tw + 18.0, tip_h = 20.0;
            double tip_x = ix + icon_sz / 2.0 - tip_w / 2.0, tip_y = dock_y - tip_h - 4.0;
            if (tip_x < 8.0) tip_x = 8.0;
            if (tip_x + tip_w > (double)w - 8.0) tip_x = (double)w - 8.0 - tip_w;
            rounded_rect(cr, tip_x, tip_y, tip_w, tip_h, 9.0);
            cairo_set_source_rgba(cr, 0.075, 0.105, 0.165, 0.92);
            cairo_fill_preserve(cr);
            cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.18);
            cairo_set_line_width(cr, 1.0);
            cairo_stroke(cr);
            draw_text(cr, layout, items[i].tip, tip_x + 9.0, tip_y + tip_h / 2.0, 0.96, 0.98, 1.0, 0.96);
        }
        add_hitbox(st, ix - 4.0, dock_y, icon_sz + 8.0, dock_h, items[i].act);
        ix += icon_sz + icon_gap;
    }
}

static void buf_release(void *d, struct wl_buffer *b) { (void)d; wl_buffer_destroy(b); }
static const struct wl_buffer_listener buf_listener = { .release = buf_release };

static void draw_bar(BarState *st) {
    if (!st->configured || st->width <= 0 || st->height <= 0 || !st->shm) return;
    int w = st->width, h = st->height, stride = w * 4;
    size_t size = (size_t)stride * (size_t)h;
    int fd = memfd_create("cedryu-shell-bar", MFD_CLOEXEC);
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
    PangoFontDescription *font = pango_font_description_from_string("TASA Orbiter, WenQuanYi Micro Hei, DejaVu Sans 9.2");
    pango_layout_set_font_description(layout, font);

    st->hit_count = 0;
    if (st->mode == MODE_TOP) draw_top_bar(st, cr, layout);
    else                      draw_dock_bar(st, cr, layout);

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
    st->ptr_x = wl_fixed_to_double(sx); st->ptr_y = wl_fixed_to_double(sy);
    ActionId h = hit_test(st, st->ptr_x, st->ptr_y);
    if (h != st->hovered) { st->hovered = h; st->needs_redraw = true; }
}
static void ptr_leave(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf) {
    (void)p; (void)s; (void)sf; BarState *st = d;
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
    int def_h = (st->mode == MODE_TOP) ? TOP_BAR_H : DOCK_BAR_H;
    st->width = (int)w; st->height = h > 0 ? (int)h : def_h;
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

int main(int argc, char **argv) {
    signal(SIGCHLD, SIG_IGN);
    BarState st; memset(&st, 0, sizeof(st));
    st.running = true;
    st.mode = (argc > 1 && strcmp(argv[1], "--dock") == 0) ? MODE_DOCK : MODE_TOP;
    st.display = wl_display_connect(NULL);
    if (!st.display) return 1;
    st.registry = wl_display_get_registry(st.display);
    wl_registry_add_listener(st.registry, &reg_listener, &st);
    wl_display_roundtrip(st.display);
    if (!st.compositor || !st.shm || !st.layer_shell) return 1;

    int bar_h = (st.mode == MODE_TOP) ? TOP_BAR_H : DOCK_BAR_H;
    int excl_h = (st.mode == MODE_TOP) ? TOP_BAR_H : DOCK_EXCL_H;
    uint32_t anchor = (st.mode == MODE_TOP)
        ? (ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT)
        : (ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT);

    st.surface = wl_compositor_create_surface(st.compositor);
    st.layer_surface = zwlr_layer_shell_v1_get_layer_surface(
        st.layer_shell, st.surface, NULL, ZWLR_LAYER_SHELL_V1_LAYER_TOP,
        st.mode == MODE_TOP ? "cedryu-topbar" : "cedryu-dock");
    zwlr_layer_surface_v1_set_size(st.layer_surface, 0, (uint32_t)bar_h);
    zwlr_layer_surface_v1_set_anchor(st.layer_surface, anchor);
    zwlr_layer_surface_v1_set_exclusive_zone(st.layer_surface, excl_h);
    zwlr_layer_surface_v1_add_listener(st.layer_surface, &layer_listener, &st);
    wl_surface_commit(st.surface);

    st.prev_cpu = read_cpu();
    wl_display_roundtrip(st.display);
    int wl_fd = wl_display_get_fd(st.display);
    time_t last_tick = 0;

    while (st.running) {
        if (st.mode == MODE_TOP) {
            time_t now = time(NULL);
            if (now - last_tick >= 2) {
                CpuSample cur = read_cpu();
                uint64_t dt = cur.total > st.prev_cpu.total ? cur.total - st.prev_cpu.total : 0;
                uint64_t di = cur.idle > st.prev_cpu.idle ? cur.idle - st.prev_cpu.idle : 0;
                st.cpu_pct = (dt > 0 && dt >= di) ? (int)(((dt - di) * 100) / dt) : 0;
                st.prev_cpu = cur; last_tick = now; st.needs_redraw = true;
            }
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
  "$BAR_DIR/cedryu-shell-bar.c" \
  "$BAR_DIR/wlr-layer-shell-unstable-v1-client-protocol.c" \
  "$BAR_DIR/xdg-shell-client-protocol.c" \
  $LIBS -lm -o "$OVL/usr/bin/cedryu-shell-bar"
"$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip" "$OVL/usr/bin/cedryu-shell-bar"
ls -lh "$OVL/usr/bin/cedryu-shell-bar"

# 6. 更新 autostart：載入流光桌布 + 頂部選單列 + 底部懸浮玻璃 Dock
cat > "$OVL/etc/xdg/labwc/autostart" <<'EOF'
#!/bin/sh
if [ -f /usr/share/backgrounds/cedryu-bloom.png ]; then
  swaybg -i /usr/share/backgrounds/cedryu-bloom.png -m fill >/dev/null 2>&1 &
else
  swaybg -c '#0B1020' >/dev/null 2>&1 &
fi

if [ -x /usr/bin/cedryu-shell-bar ]; then
  /usr/bin/cedryu-shell-bar --top  >/tmp/cedryu-topbar.log 2>&1 &
  /usr/bin/cedryu-shell-bar --dock >/tmp/cedryu-dock.log 2>&1 &
elif [ -x /usr/bin/cedryu-island-bar ]; then
  /usr/bin/cedryu-island-bar >/tmp/cedryu-bar.log 2>&1 &
fi

command -v mako >/dev/null 2>&1 && mako >/dev/null 2>&1 &
if command -v swayidle >/dev/null 2>&1 && command -v swaylock >/dev/null 2>&1; then
  swayidle -w \
    timeout 300 'swaylock -f -c 0B1020' \
    timeout 420 'wlopm --off "*"' \
    resume 'wlopm --on "*"' \
    before-sleep 'swaylock -f -c 0B1020' >/dev/null 2>&1 &
fi

(sleep 0.35 && exec foot -T "Cedryu OS" /usr/bin/cedryu-welcome) >/dev/null 2>&1 &
EOF
chmod 0755 "$OVL/etc/xdg/labwc/autostart"

# 7. 快速重打包並更新備份快照
cd "$BR"
make BR2_EXTERNAL="$EXT"
fsck.erofs "$BR/output/images/rootfs.erofs" && echo "CEDRYU AURA FUSION UI OK"
mkdir -p "$REL"
cp -f "$BR/output/images/rootfs.erofs" "$REL/"
