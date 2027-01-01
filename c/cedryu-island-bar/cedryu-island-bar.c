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
