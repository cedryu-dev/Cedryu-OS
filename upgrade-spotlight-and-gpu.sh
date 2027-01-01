#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH

IND="$HOME/dev/cedryu-independent"
OVL="$IND/overlay"
BR="$IND/buildroot"
EXT="$IND/br2-external"
REL="$IND/releases/v0.2.0-obsidian-labwc"
SPOT_DIR="$IND/c/cedryu-spotlight"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
SCANNER="$BR/output/host/bin/wayland-scanner"
PKGCONF="$BR/output/host/bin/pkgconf"

mkdir -p "$SPOT_DIR" "$OVL/usr/bin" "$OVL/etc/fonts"

XDG_XML="$SYSROOT/usr/share/wayland-protocols/stable/xdg-shell/xdg-shell.xml"
LAYER_XML="$(find "$BR/output/build/labwc-"* "$BR/output/build/wlroots-"* -name 'wlr-layer-shell-unstable-v1.xml' 2>/dev/null | head -n1)"

"$SCANNER" client-header "$XDG_XML" "$SPOT_DIR/xdg-shell-client-protocol.h"
"$SCANNER" private-code  "$XDG_XML" "$SPOT_DIR/xdg-shell-client-protocol.c"
"$SCANNER" client-header "$LAYER_XML" "$SPOT_DIR/wlr-layer-shell-unstable-v1-client-protocol.h"
"$SCANNER" private-code  "$LAYER_XML" "$SPOT_DIR/wlr-layer-shell-unstable-v1-client-protocol.c"

cat > "$SPOT_DIR/cedryu-spotlight.c" <<'CEOF'
#define _GNU_SOURCE
#include <cairo/cairo.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <pango/pangocairo.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#include <wayland-client.h>
#include <xkbcommon/xkbcommon.h>

#include "wlr-layer-shell-unstable-v1-client-protocol.h"

#define CARD_W 580.0
#define CARD_R 20.0
#define INPUT_H 58.0
#define ROW_H 48.0
#define MAX_VISIBLE 6
#define MAX_ITEMS 256
#define BTN_LEFT 0x110

typedef struct {
    char title[80];
    char subtitle[128];
    char cmd[384];
    double r1, g1, b1, r2, g2, b2;
    int icon_kind;
} AppEntry;

typedef struct {
    struct wl_display *display;
    struct wl_registry *registry;
    struct wl_compositor *compositor;
    struct wl_shm *shm;
    struct zwlr_layer_shell_v1 *layer_shell;
    struct wl_seat *seat;
    struct wl_pointer *pointer;
    struct wl_keyboard *keyboard;
    struct wl_surface *surface;
    struct zwlr_layer_surface_v1 *layer_surface;

    struct xkb_context *xkb_ctx;
    struct xkb_keymap *xkb_keymap;
    struct xkb_state *xkb_state;

    int width, height;
    bool configured, running, needs_redraw;
    double ptr_x, ptr_y;

    char query[128];
    int query_len;

    AppEntry items[MAX_ITEMS];
    int item_count;
    int matches[MAX_ITEMS];
    int match_count;
    int selected;

    double card_x, card_y, card_w, card_h;
    uint32_t *bg_blur;
    int bg_w, bg_h;
} SpotState;

static void box_blur_h(const uint32_t *src, uint32_t *dst, int w, int h, int rad) {
    double inv = 1.0 / (2 * rad + 1);
    for (int y = 0; y < h; y++) {
        const uint32_t *srow = src + y * w;
        uint32_t *drow = dst + y * w;
        int sr = 0, sg = 0, sb = 0;
        for (int i = -rad; i <= rad; i++) {
            int x = i < 0 ? 0 : (i >= w ? w - 1 : i);
            uint32_t p = srow[x];
            sr += (p >> 16) & 0xff; sg += (p >> 8) & 0xff; sb += p & 0xff;
        }
        for (int x = 0; x < w; x++) {
            drow[x] = 0xff000000u | ((uint32_t)(uint8_t)(sr * inv) << 16) |
                      ((uint32_t)(uint8_t)(sg * inv) << 8) | (uint8_t)(sb * inv);
            int x_out = x - rad; if (x_out < 0) x_out = 0;
            int x_in  = x + rad + 1; if (x_in >= w) x_in = w - 1;
            uint32_t po = srow[x_out], pi = srow[x_in];
            sr += ((pi >> 16) & 0xff) - ((po >> 16) & 0xff);
            sg += ((pi >> 8) & 0xff)  - ((po >> 8) & 0xff);
            sb += (pi & 0xff)         - (po & 0xff);
        }
    }
}

static void box_blur_v(const uint32_t *src, uint32_t *dst, int w, int h, int rad) {
    double inv = 1.0 / (2 * rad + 1);
    for (int x = 0; x < w; x++) {
        int sr = 0, sg = 0, sb = 0;
        for (int i = -rad; i <= rad; i++) {
            int y = i < 0 ? 0 : (i >= h ? h - 1 : i);
            uint32_t p = src[y * w + x];
            sr += (p >> 16) & 0xff; sg += (p >> 8) & 0xff; sb += p & 0xff;
        }
        for (int y = 0; y < h; y++) {
            dst[y * w + x] = 0xff000000u | ((uint32_t)(uint8_t)(sr * inv) << 16) |
                             ((uint32_t)(uint8_t)(sg * inv) << 8) | (uint8_t)(sb * inv);
            int y_out = y - rad; if (y_out < 0) y_out = 0;
            int y_in  = y + rad + 1; if (y_in >= h) y_in = h - 1;
            uint32_t po = src[y_out * w + x], pi = src[y_in * w + x];
            sr += ((pi >> 16) & 0xff) - ((po >> 16) & 0xff);
            sg += ((pi >> 8) & 0xff)  - ((po >> 8) & 0xff);
            sb += (pi & 0xff)         - (po & 0xff);
        }
    }
}

static void ensure_blurred_wallpaper(SpotState *st, int target_w, int target_h) {
    if (st->bg_blur && st->bg_w == target_w && st->bg_h == target_h) return;
    free(st->bg_blur);
    st->bg_blur = NULL;

    const char *wp = "/usr/share/backgrounds/cedryu-bloom.png";
    if (access(wp, R_OK) != 0) wp = "/usr/share/backgrounds/cedryu-mountain.png";
    if (access(wp, R_OK) != 0) return;

    cairo_surface_t *raw = cairo_image_surface_create_from_png(wp);
    if (cairo_surface_status(raw) != CAIRO_STATUS_SUCCESS) {
        cairo_surface_destroy(raw);
        return;
    }
    int rw = cairo_image_surface_get_width(raw);
    int rh = cairo_image_surface_get_height(raw);
    if (rw <= 0 || rh <= 0) { cairo_surface_destroy(raw); return; }

    uint32_t *buf_a = calloc((size_t)target_w * (size_t)target_h, sizeof(uint32_t));
    uint32_t *buf_b = calloc((size_t)target_w * (size_t)target_h, sizeof(uint32_t));
    if (!buf_a || !buf_b) {
        free(buf_a); free(buf_b);
        cairo_surface_destroy(raw);
        return;
    }

    cairo_surface_t *scaled = cairo_image_surface_create_for_data(
        (unsigned char *)buf_a, CAIRO_FORMAT_ARGB32, target_w, target_h, target_w * 4);
    cairo_t *cr = cairo_create(scaled);
    double sx = (double)target_w / (double)rw, sy = (double)target_h / (double)rh;
    double sc = sx > sy ? sx : sy;
    cairo_scale(cr, sc, sc);
    cairo_set_source_surface(cr, raw, ((double)target_w / sc - rw) * 0.5, ((double)target_h / sc - rh) * 0.5);
    cairo_paint(cr);
    cairo_destroy(cr);
    cairo_surface_destroy(scaled);
    cairo_surface_destroy(raw);

    for (int pass = 0; pass < 3; pass++) {
        box_blur_h(buf_a, buf_b, target_w, target_h, 22);
        box_blur_v(buf_b, buf_a, target_w, target_h, 22);
    }
    free(buf_b);
    st->bg_blur = buf_a;
    st->bg_w = target_w;
    st->bg_h = target_h;
}

static void spawn_and_quit(SpotState *st, const char *cmd) {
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
    st->running = false;
}

static void add_entry(SpotState *st, const char *title, const char *sub, const char *cmd,
                      double r1, double g1, double b1, double r2, double g2, double b2, int kind) {
    if (st->item_count >= MAX_ITEMS) return;
    AppEntry *e = &st->items[st->item_count++];
    snprintf(e->title, sizeof(e->title), "%s", title);
    snprintf(e->subtitle, sizeof(e->subtitle), "%s", sub);
    snprintf(e->cmd, sizeof(e->cmd), "%s", cmd);
    e->r1 = r1; e->g1 = g1; e->b1 = b1;
    e->r2 = r2; e->g2 = g2; e->b2 = b2;
    e->icon_kind = kind;
}

static bool is_safe_name(const char *s) {
    if (!s || !*s) return false;
    for (const char *p = s; *p; p++) {
        char c = *p;
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.')) return false;
    }
    return true;
}

static bool has_cmd_name(SpotState *st, const char *name) {
    for (int i = 0; i < st->item_count; i++) {
        if (strcmp(st->items[i].title, name) == 0) return true;
    }
    return false;
}

static void load_entries(SpotState *st) {
    st->item_count = 0;
    add_entry(st, "終端機 (Terminal)", "foot · 開啟新 Wayland 終端視窗", "exec foot -T 'Terminal'",
              0.12, 0.16, 0.24, 0.21, 0.27, 0.36, 0);
    add_entry(st, "Cedryu 控制中心", "cedryu-panel · 系統儀表板、網路與狀態",
              "pkill -f '/usr/bin/cedryu-panel' 2>/dev/null; exec foot --app-id=cedryu-panel -T 'Cedryu Control Center' /usr/bin/cedryu-panel",
              0.02, 0.59, 0.41, 0.08, 0.72, 0.65, 1);
    add_entry(st, "系統即時監控 (Activity)", "top · 查看 CPU 與記憶體行程",
              "exec foot -T 'System Monitor' sh -c 'top -d 1'",
              0.31, 0.28, 0.90, 0.55, 0.36, 0.97, 2);
    add_entry(st, "持久資料碟檔案 (/data)", "瀏覽可讀寫 ext4 資料分割區",
              "exec foot -T 'Files (/data)' sh -c 'cd /data && ls -la --color=auto; export PS1=\"files $ \"; exec /bin/sh -i'",
              0.85, 0.47, 0.02, 0.98, 0.75, 0.14, 3);
    add_entry(st, "重新載入桌面主題", "labwc -r · 即時套用視窗與快捷鍵設定",
              "exec labwc -r",
              0.06, 0.65, 0.91, 0.22, 0.74, 0.97, 1);
    add_entry(st, "重新啟動系統 (Reboot)", "安全同步並重開機",
              "exec sudo /sbin/reboot",
              0.85, 0.45, 0.12, 0.96, 0.62, 0.18, 4);
    add_entry(st, "安全關機 (Power Off)", "關閉 Cedryu OS 電源",
              "exec sudo /sbin/poweroff",
              0.88, 0.11, 0.28, 0.98, 0.44, 0.52, 5);

    const char *dirs[2] = {"/usr/local/bin", "/usr/bin"};
    for (int d = 0; d < 2; d++) {
        DIR *dir = opendir(dirs[d]);
        if (!dir) continue;
        struct dirent *de;
        while ((de = readdir(dir)) != NULL && st->item_count < MAX_ITEMS) {
            const char *nm = de->d_name;
            size_t nlen = strlen(nm);
            if (nm[0] == '.' || nlen > 48 || !is_safe_name(nm)) continue;
            if (strncmp(nm, "cedryu-shell-bar", 16) == 0 ||
                strncmp(nm, "cedryu-spotlight", 16) == 0 ||
                strncmp(nm, "cedryu-launcher", 15) == 0 ||
                strncmp(nm, "cedryu-island-bar", 17) == 0 ||
                strcmp(nm, "foot") == 0 || strcmp(nm, "labwc") == 0) continue;

            char full[128];
            snprintf(full, sizeof(full), "%s/%.48s", dirs[d], nm);
            struct stat sb;
            if (stat(full, &sb) == 0 && S_ISREG(sb.st_mode) && (sb.st_mode & S_IXUSR) && !has_cmd_name(st, nm)) {
                char cmd[384];
                snprintf(cmd, sizeof(cmd),
                         "exec foot -T '%.48s' sh -c '%s; printf \"\\n[按 Enter 關閉]\"; read _'",
                         nm, full);
                add_entry(st, nm, full, cmd, 0.16, 0.22, 0.32, 0.25, 0.34, 0.48, 6);
            }
        }
        closedir(dir);
    }
}

static void update_filter(SpotState *st) {
    st->match_count = 0;
    for (int i = 0; i < st->item_count; i++) {
        if (st->query_len == 0 ||
            strcasestr(st->items[i].title, st->query) != NULL ||
            strcasestr(st->items[i].subtitle, st->query) != NULL) {
            st->matches[st->match_count++] = i;
        }
    }
    if (st->selected >= st->match_count) st->selected = st->match_count > 0 ? st->match_count - 1 : 0;
    if (st->selected < 0) st->selected = 0;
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

static void draw_mini_icon(cairo_t *cr, double x, double y, double sz, const AppEntry *e) {
    cairo_pattern_t *pat = cairo_pattern_create_linear(x, y, x + sz, y + sz);
    cairo_pattern_add_color_stop_rgba(pat, 0.0, e->r1, e->g1, e->b1, 1.0);
    cairo_pattern_add_color_stop_rgba(pat, 1.0, e->r2, e->g2, e->b2, 1.0);
    rounded_rect(cr, x, y, sz, sz, 8.5);
    cairo_set_source(cr, pat);
    cairo_fill(cr);
    cairo_pattern_destroy(pat);

    rounded_rect(cr, x + 0.5, y + 0.5, sz - 1.0, sz - 1.0, 8.0);
    cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.24);
    cairo_set_line_width(cr, 1.0);
    cairo_stroke(cr);

    double cx = x + sz / 2.0, cy = y + sz / 2.0;
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND);
    cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND);
    cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.95);
    cairo_set_line_width(cr, 2.0);

    if (e->icon_kind == 0 || e->icon_kind == 6) {
        cairo_move_to(cr, cx - 6.0, cy - 4.0);
        cairo_line_to(cr, cx - 1.5, cy);
        cairo_line_to(cr, cx - 6.0, cy + 4.0);
        cairo_stroke(cr);
        cairo_move_to(cr, cx + 1.0, cy + 4.0);
        cairo_line_to(cr, cx + 6.5, cy + 4.0);
        cairo_stroke(cr);
    } else if (e->icon_kind == 1) {
        cairo_move_to(cr, cx - 6.5, cy - 3.5); cairo_line_to(cr, cx + 6.5, cy - 3.5); cairo_stroke(cr);
        cairo_move_to(cr, cx - 6.5, cy + 3.5); cairo_line_to(cr, cx + 6.5, cy + 3.5); cairo_stroke(cr);
        cairo_arc(cr, cx - 2.5, cy - 3.5, 2.3, 0, 6.283185); cairo_fill(cr);
        cairo_arc(cr, cx + 3.0, cy + 3.5, 2.3, 0, 6.283185); cairo_fill(cr);
    } else if (e->icon_kind == 2) {
        cairo_move_to(cr, cx - 7.5, cy + 1.0);
        cairo_line_to(cr, cx - 3.5, cy + 1.0);
        cairo_line_to(cr, cx - 1.5, cy - 5.5);
        cairo_line_to(cr, cx + 2.0, cy + 5.5);
        cairo_line_to(cr, cx + 4.0, cy - 0.5);
        cairo_line_to(cr, cx + 7.5, cy - 0.5);
        cairo_stroke(cr);
    } else if (e->icon_kind == 3) {
        rounded_rect(cr, cx - 7.5, cy - 5.5, 6.5, 3.5, 1.4); cairo_fill(cr);
        rounded_rect(cr, cx - 7.5, cy - 3.2, 15.0, 9.5, 2.2); cairo_fill(cr);
    } else {
        cairo_new_sub_path(cr);
        cairo_arc(cr, cx, cy + 0.6, 5.6, -0.95, 4.09);
        cairo_stroke(cr);
        cairo_move_to(cr, cx, cy - 6.5);
        cairo_line_to(cr, cx, cy - 0.5);
        cairo_stroke(cr);
    }
}

static void draw_pango(cairo_t *cr, PangoLayout *ly, PangoFontDescription *fd,
                       const char *txt, double x, double cy,
                       double r, double g, double b, double a) {
    int iw = 0, ih = 0;
    pango_layout_set_font_description(ly, fd);
    pango_layout_set_text(ly, txt, -1);
    pango_layout_get_pixel_size(ly, &iw, &ih);
    cairo_set_source_rgba(cr, r, g, b, a);
    cairo_move_to(cr, x, cy - ih / 2.0);
    pango_cairo_show_layout(cr, ly);
}

static void buf_release(void *d, struct wl_buffer *b) { (void)d; wl_buffer_destroy(b); }
static const struct wl_buffer_listener buf_listener = { .release = buf_release };

static void render_spotlight(SpotState *st) {
    if (!st->configured || st->width <= 0 || st->height <= 0 || !st->shm) return;
    int w = st->width, h = st->height, stride = w * 4;
    ensure_blurred_wallpaper(st, w, h);

    size_t size = (size_t)stride * (size_t)h;
    int fd = memfd_create("cedryu-spotlight", MFD_CLOEXEC);
    if (fd < 0) return;
    if (ftruncate(fd, (off_t)size) < 0) { close(fd); return; }
    void *data = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (data == MAP_FAILED) { close(fd); return; }

    cairo_surface_t *csurf = cairo_image_surface_create_for_data(
        (unsigned char *)data, CAIRO_FORMAT_ARGB32, w, h, stride);
    cairo_t *cr = cairo_create(csurf);

    cairo_set_operator(cr, CAIRO_OPERATOR_SOURCE);
    cairo_set_source_rgba(cr, 0.025, 0.038, 0.075, 0.34);
    cairo_paint(cr);
    cairo_set_operator(cr, CAIRO_OPERATOR_OVER);

    int vis = st->match_count < MAX_VISIBLE ? st->match_count : MAX_VISIBLE;
    double list_h = vis > 0 ? (vis * ROW_H + 16.0) : 52.0;
    double cw = CARD_W < (w - 40.0) ? CARD_W : (w - 40.0);
    double ch = INPUT_H + list_h + 30.0;
    double cx = ((double)w - cw) / 2.0;
    double cy = (double)h * 0.19;

    st->card_x = cx; st->card_y = cy; st->card_w = cw; st->card_h = ch;

    for (int i = 5; i >= 1; i--) {
        double sp = i * 4.5;
        rounded_rect(cr, cx - sp, cy - sp * 0.45 + 7.0, cw + sp * 2, ch + sp * 1.5, CARD_R + sp * 0.45);
        cairo_set_source_rgba(cr, 0.0, 0.0, 0.0, 0.12);
        cairo_fill(cr);
    }

    if (st->bg_blur) {
        cairo_surface_t *bsurf = cairo_image_surface_create_for_data(
            (unsigned char *)st->bg_blur, CAIRO_FORMAT_ARGB32, st->bg_w, st->bg_h, st->bg_w * 4);
        cairo_save(cr);
        rounded_rect(cr, cx, cy, cw, ch, CARD_R);
        cairo_clip(cr);
        cairo_set_source_surface(cr, bsurf, 0, 0);
        cairo_paint(cr);
        cairo_restore(cr);
        cairo_surface_destroy(bsurf);
    }

    cairo_pattern_t *bg = cairo_pattern_create_linear(cx, cy, cx, cy + ch);
    cairo_pattern_add_color_stop_rgba(bg, 0.0, 0.086, 0.122, 0.196, st->bg_blur ? 0.68 : 0.92);
    cairo_pattern_add_color_stop_rgba(bg, 1.0, 0.059, 0.086, 0.145, st->bg_blur ? 0.76 : 0.95);
    rounded_rect(cr, cx, cy, cw, ch, CARD_R);
    cairo_set_source(cr, bg);
    cairo_fill_preserve(cr);
    cairo_pattern_destroy(bg);

    cairo_set_source_rgba(cr, 0.78, 0.89, 1.0, 0.28);
    cairo_set_line_width(cr, 1.2);
    cairo_stroke(cr);

    double sx = cx + 26.0, sy = cy + INPUT_H / 2.0;
    cairo_set_source_rgba(cr, 0.49, 0.83, 0.99, 0.96);
    cairo_set_line_width(cr, 2.2);
    cairo_arc(cr, sx - 2.0, sy - 2.0, 7.2, 0, 6.283185);
    cairo_stroke(cr);
    cairo_move_to(cr, sx + 3.4, sy + 3.4);
    cairo_line_to(cr, sx + 9.0, sy + 9.0);
    cairo_stroke(cr);

    PangoLayout *ly = pango_cairo_create_layout(cr);
    PangoFontDescription *f_input = pango_font_description_from_string("TASA Orbiter, WenQuanYi Micro Hei, DejaVu Sans 13");
    PangoFontDescription *f_title = pango_font_description_from_string("TASA Orbiter, WenQuanYi Micro Hei, DejaVu Sans Bold 10.2");
    PangoFontDescription *f_sub   = pango_font_description_from_string("TASA Orbiter, WenQuanYi Micro Hei, DejaVu Sans 8.8");

    if (st->query_len == 0) {
        draw_pango(cr, ly, f_input, "搜尋應用程式、系統工具或指令…", cx + 50.0, sy, 0.72, 0.80, 0.92, 0.72);
    } else {
        draw_pango(cr, ly, f_input, st->query, cx + 50.0, sy, 0.97, 0.99, 1.0, 0.99);
    }

    cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.11);
    cairo_set_line_width(cr, 1.0);
    cairo_move_to(cr, cx + 16.0, cy + INPUT_H);
    cairo_line_to(cr, cx + cw - 16.0, cy + INPUT_H);
    cairo_stroke(cr);

    int start_idx = 0;
    if (st->selected >= MAX_VISIBLE) start_idx = st->selected - MAX_VISIBLE + 1;

    if (vis == 0) {
        draw_pango(cr, ly, f_title, "無符合結果 — 按 Esc 關閉或重新輸入關鍵字",
                   cx + 24.0, cy + INPUT_H + 26.0, 0.70, 0.78, 0.90, 0.88);
    } else {
        for (int r = 0; r < vis; r++) {
            int m_idx = start_idx + r;
            if (m_idx >= st->match_count) break;
            const AppEntry *e = &st->items[st->matches[m_idx]];
            double ry = cy + INPUT_H + 8.0 + r * ROW_H;
            bool sel = (m_idx == st->selected);

            if (sel) {
                cairo_pattern_t *sp = cairo_pattern_create_linear(cx + 12.0, ry, cx + cw - 12.0, ry);
                cairo_pattern_add_color_stop_rgba(sp, 0.0, 0.18, 0.42, 0.68, 0.56);
                cairo_pattern_add_color_stop_rgba(sp, 1.0, 0.14, 0.30, 0.52, 0.38);
                rounded_rect(cr, cx + 10.0, ry + 2.0, cw - 20.0, ROW_H - 4.0, 12.0);
                cairo_set_source(cr, sp);
                cairo_fill_preserve(cr);
                cairo_pattern_destroy(sp);
                cairo_set_source_rgba(cr, 0.56, 0.86, 1.0, 0.42);
                cairo_set_line_width(cr, 1.0);
                cairo_stroke(cr);
                draw_pango(cr, ly, f_sub, "↵ 開啟", cx + cw - 68.0, ry + ROW_H / 2.0, 0.72, 0.91, 1.0, 0.95);
            }

            draw_mini_icon(cr, cx + 20.0, ry + (ROW_H - 32.0) / 2.0, 32.0, e);
            draw_pango(cr, ly, f_title, e->title, cx + 64.0, ry + 16.0, 0.97, 0.99, 1.0, sel ? 1.0 : 0.93);
            draw_pango(cr, ly, f_sub, e->subtitle, cx + 64.0, ry + 34.0, 0.68, 0.77, 0.89, sel ? 0.95 : 0.78);
        }
    }

    double fy = cy + ch - 15.0;
    cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.09);
    cairo_move_to(cr, cx + 16.0, cy + ch - 28.0);
    cairo_line_to(cr, cx + cw - 16.0, cy + ch - 28.0);
    cairo_stroke(cr);
    draw_pango(cr, ly, f_sub, "↑↓ 選擇  ·  Enter 啟動  ·  Esc 或點擊卡片外部關閉",
               cx + 20.0, fy, 0.64, 0.73, 0.86, 0.82);

    pango_font_description_free(f_input);
    pango_font_description_free(f_title);
    pango_font_description_free(f_sub);
    g_object_unref(ly);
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

static void activate_selected(SpotState *st) {
    if (st->match_count > 0 && st->selected >= 0 && st->selected < st->match_count) {
        const AppEntry *e = &st->items[st->matches[st->selected]];
        spawn_and_quit(st, e->cmd);
    }
}

static void ptr_enter(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf, wl_fixed_t sx, wl_fixed_t sy) {
    (void)p; (void)s; (void)sf; SpotState *st = d;
    st->ptr_x = wl_fixed_to_double(sx); st->ptr_y = wl_fixed_to_double(sy);
}
static void ptr_leave(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf) { (void)d; (void)p; (void)s; (void)sf; }
static void ptr_motion(void *d, struct wl_pointer *p, uint32_t t, wl_fixed_t sx, wl_fixed_t sy) {
    (void)p; (void)t; SpotState *st = d;
    st->ptr_x = wl_fixed_to_double(sx); st->ptr_y = wl_fixed_to_double(sy);
    if (st->ptr_x >= st->card_x + 10.0 && st->ptr_x <= st->card_x + st->card_w - 10.0) {
        double rel_y = st->ptr_y - (st->card_y + INPUT_H + 8.0);
        int vis = st->match_count < MAX_VISIBLE ? st->match_count : MAX_VISIBLE;
        if (rel_y >= 0 && rel_y < vis * ROW_H) {
            int start_idx = st->selected >= MAX_VISIBLE ? (st->selected - MAX_VISIBLE + 1) : 0;
            int idx = start_idx + (int)(rel_y / ROW_H);
            if (idx >= 0 && idx < st->match_count && idx != st->selected) {
                st->selected = idx; st->needs_redraw = true;
            }
        }
    }
}
static void ptr_button(void *d, struct wl_pointer *p, uint32_t s, uint32_t t, uint32_t btn, uint32_t state) {
    (void)p; (void)s; (void)t; SpotState *st = d;
    if (btn == BTN_LEFT && state == WL_POINTER_BUTTON_STATE_PRESSED) {
        if (st->ptr_x < st->card_x || st->ptr_x > st->card_x + st->card_w ||
            st->ptr_y < st->card_y || st->ptr_y > st->card_y + st->card_h) {
            st->running = false; return;
        }
        double rel_y = st->ptr_y - (st->card_y + INPUT_H + 8.0);
        int vis = st->match_count < MAX_VISIBLE ? st->match_count : MAX_VISIBLE;
        if (rel_y >= 0 && rel_y < vis * ROW_H) activate_selected(st);
    }
}
static void ptr_axis(void *d, struct wl_pointer *p, uint32_t t, uint32_t a, wl_fixed_t v) { (void)d; (void)p; (void)t; (void)a; (void)v; }
static const struct wl_pointer_listener pointer_listener = {
    .enter = ptr_enter, .leave = ptr_leave, .motion = ptr_motion, .button = ptr_button, .axis = ptr_axis
};

static void kbd_keymap(void *d, struct wl_keyboard *k, uint32_t fmt, int32_t fd, uint32_t sz) {
    (void)k; SpotState *st = d;
    if (fmt != WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1) { close(fd); return; }
    char *map_str = mmap(NULL, sz, PROT_READ, MAP_PRIVATE, fd, 0);
    if (map_str == MAP_FAILED) { close(fd); return; }
    if (st->xkb_state) xkb_state_unref(st->xkb_state);
    if (st->xkb_keymap) xkb_keymap_unref(st->xkb_keymap);
    st->xkb_keymap = xkb_keymap_new_from_string(st->xkb_ctx, map_str,
                                                XKB_KEYMAP_FORMAT_TEXT_V1, XKB_KEYMAP_COMPILE_NO_FLAGS);
    munmap(map_str, sz);
    close(fd);
    if (st->xkb_keymap) st->xkb_state = xkb_state_new(st->xkb_keymap);
}
static void kbd_enter(void *d, struct wl_keyboard *k, uint32_t s, struct wl_surface *sf, struct wl_array *keys) { (void)d; (void)k; (void)s; (void)sf; (void)keys; }
static void kbd_leave(void *d, struct wl_keyboard *k, uint32_t s, struct wl_surface *sf) { (void)d; (void)k; (void)s; (void)sf; }
static void kbd_key(void *d, struct wl_keyboard *k, uint32_t s, uint32_t t, uint32_t key, uint32_t state) {
    (void)k; (void)s; (void)t; SpotState *st = d;
    if (state != WL_KEYBOARD_KEY_STATE_PRESSED || !st->xkb_state) return;
    xkb_keysym_t sym = xkb_state_key_get_one_sym(st->xkb_state, key + 8);
    if (sym == XKB_KEY_Escape) {
        st->running = false;
    } else if (sym == XKB_KEY_Return || sym == XKB_KEY_KP_Enter) {
        activate_selected(st);
    } else if (sym == XKB_KEY_Down || sym == XKB_KEY_Tab) {
        if (st->match_count > 0) { st->selected = (st->selected + 1) % st->match_count; st->needs_redraw = true; }
    } else if (sym == XKB_KEY_Up) {
        if (st->match_count > 0) { st->selected = (st->selected - 1 + st->match_count) % st->match_count; st->needs_redraw = true; }
    } else if (sym == XKB_KEY_BackSpace) {
        if (st->query_len > 0) {
            while (st->query_len > 0 && (st->query[st->query_len - 1] & 0xC0) == 0x80) st->query_len--;
            if (st->query_len > 0) st->query_len--;
            st->query[st->query_len] = '\0';
            st->selected = 0; update_filter(st); st->needs_redraw = true;
        }
    } else {
        char utf8[16];
        int n = xkb_state_key_get_utf8(st->xkb_state, key + 8, utf8, sizeof(utf8));
        if (n > 0 && (unsigned char)utf8[0] >= 0x20 && utf8[0] != 0x7f) {
            if (st->query_len + n < (int)sizeof(st->query) - 1) {
                memcpy(st->query + st->query_len, utf8, (size_t)n);
                st->query_len += n; st->query[st->query_len] = '\0';
                st->selected = 0; update_filter(st); st->needs_redraw = true;
            }
        }
    }
}
static void kbd_modifiers(void *d, struct wl_keyboard *k, uint32_t s, uint32_t dep, uint32_t lat, uint32_t lck, uint32_t grp) {
    (void)k; (void)s; SpotState *st = d;
    if (st->xkb_state) xkb_state_update_mask(st->xkb_state, dep, lat, lck, 0, 0, grp);
}
static void kbd_repeat(void *d, struct wl_keyboard *k, int32_t rate, int32_t delay) { (void)d; (void)k; (void)rate; (void)delay; }
static const struct wl_keyboard_listener keyboard_listener = {
    .keymap = kbd_keymap, .enter = kbd_enter, .leave = kbd_leave,
    .key = kbd_key, .modifiers = kbd_modifiers, .repeat_info = kbd_repeat
};

static void seat_caps(void *d, struct wl_seat *seat, uint32_t caps) {
    SpotState *st = d;
    if ((caps & WL_SEAT_CAPABILITY_POINTER) && !st->pointer) {
        st->pointer = wl_seat_get_pointer(seat);
        wl_pointer_add_listener(st->pointer, &pointer_listener, st);
    }
    if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && !st->keyboard) {
        st->keyboard = wl_seat_get_keyboard(seat);
        wl_keyboard_add_listener(st->keyboard, &keyboard_listener, st);
    }
}
static void seat_name(void *d, struct wl_seat *s, const char *n) { (void)d; (void)s; (void)n; }
static const struct wl_seat_listener seat_listener = { .capabilities = seat_caps, .name = seat_name };

static void layer_configure(void *d, struct zwlr_layer_surface_v1 *surf, uint32_t serial, uint32_t w, uint32_t h) {
    SpotState *st = d;
    zwlr_layer_surface_v1_ack_configure(surf, serial);
    st->width = w > 0 ? (int)w : 1280;
    st->height = h > 0 ? (int)h : 800;
    st->configured = true; st->needs_redraw = true;
}
static void layer_closed(void *d, struct zwlr_layer_surface_v1 *s) { (void)s; ((SpotState *)d)->running = false; }
static const struct zwlr_layer_surface_v1_listener layer_listener = {
    .configure = layer_configure, .closed = layer_closed
};

static void reg_global(void *d, struct wl_registry *reg, uint32_t name, const char *iface, uint32_t ver) {
    SpotState *st = d;
    if (strcmp(iface, wl_compositor_interface.name) == 0)
        st->compositor = wl_registry_bind(reg, name, &wl_compositor_interface, ver < 4 ? ver : 4);
    else if (strcmp(iface, wl_shm_interface.name) == 0)
        st->shm = wl_registry_bind(reg, name, &wl_shm_interface, 1);
    else if (strcmp(iface, zwlr_layer_shell_v1_interface.name) == 0)
        st->layer_shell = wl_registry_bind(reg, name, &zwlr_layer_shell_v1_interface, 1);
    else if (strcmp(iface, wl_seat_interface.name) == 0) {
        st->seat = wl_registry_bind(reg, name, &wl_seat_interface, ver < 5 ? ver : 5);
        wl_seat_add_listener(st->seat, &seat_listener, st);
    }
}
static void reg_remove(void *d, struct wl_registry *r, uint32_t n) { (void)d; (void)r; (void)n; }
static const struct wl_registry_listener reg_listener = { .global = reg_global, .global_remove = reg_remove };

int main(void) {
    int lock_fd = open("/tmp/cedryu-spotlight.lock", O_CREAT | O_RDWR, 0600);
    if (lock_fd >= 0 && lockf(lock_fd, F_TLOCK, 0) != 0) {
        int rc = system("pkill -x cedryu-spotlight 2>/dev/null");
        (void)rc;
        return 0;
    }

    signal(SIGCHLD, SIG_IGN);
    SpotState st; memset(&st, 0, sizeof(st));
    st.running = true;
    st.xkb_ctx = xkb_context_new(XKB_CONTEXT_NO_FLAGS);
    load_entries(&st);
    update_filter(&st);

    st.display = wl_display_connect(NULL);
    if (!st.display) return 1;
    st.registry = wl_display_get_registry(st.display);
    wl_registry_add_listener(st.registry, &reg_listener, &st);
    wl_display_roundtrip(st.display);
    if (!st.compositor || !st.shm || !st.layer_shell) return 1;

    st.surface = wl_compositor_create_surface(st.compositor);
    st.layer_surface = zwlr_layer_shell_v1_get_layer_surface(
        st.layer_shell, st.surface, NULL, ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, "cedryu-spotlight");
    zwlr_layer_surface_v1_set_size(st.layer_surface, 0, 0);
    zwlr_layer_surface_v1_set_anchor(st.layer_surface,
        ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM |
        ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT);
    zwlr_layer_surface_v1_set_exclusive_zone(st.layer_surface, -1);
    zwlr_layer_surface_v1_set_keyboard_interactivity(st.layer_surface, 1);
    zwlr_layer_surface_v1_add_listener(st.layer_surface, &layer_listener, &st);
    wl_surface_commit(st.surface);
    wl_display_roundtrip(st.display);

    int wl_fd = wl_display_get_fd(st.display);
    while (st.running) {
        if (st.needs_redraw && st.configured) render_spotlight(&st);
        while (wl_display_prepare_read(st.display) != 0) wl_display_dispatch_pending(st.display);
        wl_display_flush(st.display);
        struct pollfd pfd = { .fd = wl_fd, .events = POLLIN };
        if (poll(&pfd, 1, 500) > 0) {
            wl_display_read_events(st.display);
            wl_display_dispatch_pending(st.display);
        } else {
            wl_display_cancel_read(st.display);
        }
    }

    free(st.bg_blur);
    if (st.xkb_state) xkb_state_unref(st.xkb_state);
    if (st.xkb_keymap) xkb_keymap_unref(st.xkb_keymap);
    if (st.xkb_ctx) xkb_context_unref(st.xkb_ctx);
    wl_display_disconnect(st.display);
    return 0;
}
CEOF

CFLAGS="$(PKG_CONFIG_SYSROOT_DIR="$SYSROOT" PKG_CONFIG_LIBDIR="$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig" "$PKGCONF" --cflags wayland-client cairo pangocairo xkbcommon)"
LIBS="$(PKG_CONFIG_SYSROOT_DIR="$SYSROOT" PKG_CONFIG_LIBDIR="$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig" "$PKGCONF" --libs wayland-client cairo pangocairo xkbcommon)"
"$CC_TARGET" -O2 -std=c11 -I"$SPOT_DIR" $CFLAGS \
  "$SPOT_DIR/cedryu-spotlight.c" \
  "$SPOT_DIR/wlr-layer-shell-unstable-v1-client-protocol.c" \
  "$SPOT_DIR/xdg-shell-client-protocol.c" \
  $LIBS -lm -o "$OVL/usr/bin/cedryu-spotlight"
"$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip" "$OVL/usr/bin/cedryu-spotlight"
ls -lh "$OVL/usr/bin/cedryu-spotlight"

# 將啟動器入口改為原生毛玻璃 cedryu-spotlight
cat > "$OVL/usr/bin/cedryu-launcher" <<'EOF'
#!/bin/sh
if [ -x /usr/bin/cedryu-spotlight ]; then
  exec /usr/bin/cedryu-spotlight
elif command -v fuzzel >/dev/null 2>&1; then
  exec fuzzel
else
  exec wmenu-run -i -p 'Cedryu › '
fi
EOF
chmod 0755 "$OVL/usr/bin/cedryu-launcher"

# 啟用 LCD 次像素抗鋸齒濾鏡，提升中英文字緣銳利度
cat > "$OVL/etc/fonts/local.conf" <<'EOF'
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
  <match target="font">
    <edit name="antialias" mode="assign"><bool>true</bool></edit>
    <edit name="hinting" mode="assign"><bool>true</bool></edit>
    <edit name="hintstyle" mode="assign"><const>hintslight</const></edit>
    <edit name="rgba" mode="assign"><const>rgb</const></edit>
    <edit name="lcdfilter" mode="assign"><const>lcddefault</const></edit>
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

cd "$BR"
make BR2_EXTERNAL="$EXT"
fsck.erofs "$BR/output/images/rootfs.erofs" && echo "CEDRYU SPOTLIGHT FROSTED LAUNCHER OK"
mkdir -p "$REL"
cp -f "$BR/output/images/rootfs.erofs" "$REL/"
