#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

IND="$HOME/dev/Cedryu-OS"
[ -d "$IND" ] || IND="$HOME/dev/cedryu-independent"
if [ -d "$IND/buildroot-2026.11/output/host" ]; then
  BR="$IND/buildroot-2026.11"
else
  BR="$IND/buildroot"
fi
EXT="$IND/br2-external"
OVL="$IND/overlay"
COMP_DIR="$IND/rust/cedryu-comp"
BAR_DIR="$IND/c/cedryu-shell-bar"
REL="$IND/releases/v0.5.0-cedryu-dock-restore"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
AR_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc-ar"
STRIP_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip"
PKGCONF="$BR/output/host/bin/pkgconf"

echo "IND=$IND"
echo "BR=$BR"
test -x "$CC_TARGET" || { echo "ERROR: 找不到交叉編譯器 $CC_TARGET"; exit 1; }
test -d "$BAR_DIR" || { echo "ERROR: 找不到 $BAR_DIR"; exit 1; }

# 0. 備份目前檔案以便回滾
BAK="$IND/releases/v0.4.4-pre-dock-bak"
mkdir -p "$BAK"
cp -a "$COMP_DIR/src" "$BAK/comp-src" 2>/dev/null || true
cp -a "$BAR_DIR/cedryu-shell-bar.c" "$BAK/cedryu-shell-bar.c" 2>/dev/null || true

# 1. 更新 Rust 合成器 (src/ssd.rs, src/state.rs, src/main.rs)
python3 - "$COMP_DIR" <<'PYEOF'
import sys, os, re

comp_dir = sys.argv[1]

# --- A. src/ssd.rs: 為 MinimizedEntry 增加唯一 id、app_id、title ---
ssd_p = os.path.join(comp_dir, "src/ssd.rs")
st_ssd = open(ssd_p, encoding="utf-8").read()
old_entry = """#[derive(Debug, Clone)]
pub struct MinimizedEntry {
    pub window: Window,
    pub saved_loc: Point<i32, Logical>,
}"""
new_entry = """#[derive(Debug, Clone)]
pub struct MinimizedEntry {
    pub id: u64,
    pub app_id: String,
    pub title: String,
    pub window: Window,
    pub saved_loc: Point<i32, Logical>,
}"""
if old_entry in st_ssd:
    st_ssd = st_ssd.replace(old_entry, new_entry, 1)
    open(ssd_p, "w", encoding="utf-8").write(st_ssd)
    print("FIXED src/ssd.rs (extended MinimizedEntry with id, app_id, title)")
elif "pub id: u64," in st_ssd and "pub title: String," in st_ssd:
    print("SKIP  src/ssd.rs (MinimizedEntry already extended)")
else:
    print("ERROR: 找不到 src/ssd.rs 的 MinimizedEntry 定義")
    sys.exit(1)

# --- B. src/state.rs: 加入 next_min_id、TSV 同步、自動清除已關閉視窗、restore_minimized_by_id 與 calloop IPC ---
state_p = os.path.join(comp_dir, "src/state.rs")
st = open(state_p, encoding="utf-8").read()

if "pub next_min_id: u64," not in st:
    st = st.replace(
        "pub minimized_windows: Vec<crate::ssd::MinimizedEntry>,",
        "pub minimized_windows: Vec<crate::ssd::MinimizedEntry>,\n    pub next_min_id: u64,",
        1,
    )
    st = st.replace(
        "minimized_windows: Vec::new(),",
        "minimized_windows: Vec::new(),\n            next_min_id: 1,",
        1,
    )
    print("FIXED src/state.rs (added next_min_id field)")

if "Self::init_dock_ipc(event_loop);" not in st:
    anchor_new = "let socket_name = Self::init_wayland_listener(display, event_loop);"
    assert anchor_new in st, "init_wayland_listener anchor missing in src/state.rs"
    st = st.replace(
        anchor_new,
        anchor_new + "\n        Self::init_dock_ipc(event_loop);\n        Self::write_minimized_tsv_slice(&[]);",
        1,
    )
    print("FIXED src/state.rs (registered init_dock_ipc + clean startup TSV)")

min_impl_pat = re.compile(
    r"impl Smallvil \{\s*/// 真正最小化作用中視窗.*?\n\}\s*\Z",
    re.S,
)
new_min_impl = """impl Smallvil {
    fn runtime_file_path(leaf: &str) -> std::path::PathBuf {
        if let Some(dir) = std::env::var_os("XDG_RUNTIME_DIR").filter(|v| !v.is_empty()) {
            std::path::PathBuf::from(dir).join(leaf)
        } else {
            let uid = unsafe { libc::geteuid() };
            std::path::PathBuf::from(format!("/run/user/{uid}/{leaf}"))
        }
    }

    fn sanitize_tsv_field(s: &str, fallback: &str) -> String {
        let cleaned: String = s
            .chars()
            .map(|c| if c == '\\t' || c == '\\n' || c == '\\r' { ' ' } else { c })
            .collect();
        let trimmed = cleaned.trim();
        if trimmed.is_empty() {
            fallback.to_string()
        } else {
            trimmed.chars().take(80).collect()
        }
    }

    fn extract_window_meta(window: &smithay::desktop::Window) -> (String, String) {
        if let Some(top) = window.toplevel() {
            let (app_id, title) = smithay::wayland::compositor::with_states(top.wl_surface(), |states| {
                if let Some(data) = states
                    .data_map
                    .get::<smithay::wayland::shell::xdg::XdgToplevelSurfaceData>()
                {
                    if let Ok(guard) = data.lock() {
                        let a = guard.app_id.clone().unwrap_or_default();
                        let t = guard.title.clone().unwrap_or_default();
                        return (a, t);
                    }
                }
                (String::new(), String::new())
            });
            let clean_app = Self::sanitize_tsv_field(&app_id, "window");
            let clean_title = Self::sanitize_tsv_field(&title, &clean_app);
            (clean_app, clean_title)
        } else {
            ("window".to_string(), "Window".to_string())
        }
    }

    pub fn write_minimized_tsv_slice(entries: &[crate::ssd::MinimizedEntry]) {
        let final_path = Self::runtime_file_path("cedryu-minimized.tsv");
        let tmp_path = Self::runtime_file_path("cedryu-minimized.tsv.tmp");
        let mut out = String::new();
        for e in entries {
            out.push_str(&format!("{}\\t{}\\t{}\\n", e.id, e.app_id, e.title));
        }
        if std::fs::write(&tmp_path, out.as_bytes()).is_ok() {
            let _ = std::fs::rename(&tmp_path, &final_path);
        }
    }

    pub fn sync_minimized_ipc(&mut self) {
        use smithay::reexports::wayland_server::Resource;
        let before = self.minimized_windows.len();
        self.minimized_windows.retain(|e| {
            e.window
                .toplevel()
                .map(|t| t.wl_surface().is_alive())
                .unwrap_or(false)
        });
        if self.minimized_windows.len() != before {
            tracing::info!(
                "Pruned closed minimized windows: {} -> {}",
                before,
                self.minimized_windows.len()
            );
        }
        Self::write_minimized_tsv_slice(&self.minimized_windows);
    }

    pub fn prune_dead_minimized(&mut self) {
        use smithay::reexports::wayland_server::Resource;
        let has_dead = self.minimized_windows.iter().any(|e| {
            !e.window
                .toplevel()
                .map(|t| t.wl_surface().is_alive())
                .unwrap_or(false)
        });
        if has_dead {
            self.sync_minimized_ipc();
        }
    }

    fn activate_restored_window(&mut self, entry: crate::ssd::MinimizedEntry) {
        use smithay::utils::SERIAL_COUNTER;
        self.space.map_element(entry.window.clone(), entry.saved_loc, true);
        self.space.raise_element(&entry.window, true);
        if let Some(surf) = entry.window.toplevel().map(|t| t.wl_surface().clone()) {
            if let Some(kbd) = self.seat.get_keyboard() {
                kbd.set_focus(self, Some(surf), SERIAL_COUNTER.next_serial());
            }
        }
    }

    /// 真正最小化作用中視窗（從畫面 Space 卸載，寫入 TSV 供底部 Dock 即時顯示）
    pub fn minimize_window(&mut self, window: smithay::desktop::Window) {
        use smithay::utils::SERIAL_COUNTER;
        let saved_loc = self.space.element_location(&window).unwrap_or_default();
        let (app_id, title) = Self::extract_window_meta(&window);
        let id = self.next_min_id;
        self.next_min_id = self.next_min_id.wrapping_add(1).max(1);

        self.space.unmap_elem(&window);
        self.minimized_windows.push(crate::ssd::MinimizedEntry {
            id,
            app_id,
            title: title.clone(),
            window,
            saved_loc,
        });

        let next_focus = self
            .space
            .elements()
            .next_back()
            .and_then(|w| w.toplevel().map(|t| t.wl_surface().clone()));
        if let Some(kbd) = self.seat.get_keyboard() {
            kbd.set_focus(self, next_focus, SERIAL_COUNTER.next_serial());
        }

        tracing::info!("Minimized window id={id} title=\"{title}\"");
        self.sync_minimized_ipc();
    }

    /// 依指定 ID 精準還原最小化視窗（供底部 Dock 點擊個別圖示呼叫）
    pub fn restore_minimized_by_id(&mut self, target_id: u64) {
        self.prune_dead_minimized();
        if let Some(pos) = self.minimized_windows.iter().position(|e| e.id == target_id) {
            let entry = self.minimized_windows.remove(pos);
            tracing::info!("Restoring minimized window id={} title=\"{}\"", entry.id, entry.title);
            self.activate_restored_window(entry);
            self.sync_minimized_ipc();
        }
    }

    /// 還原最近一個最小化的視窗並置頂聚焦
    pub fn restore_last_minimized(&mut self) {
        self.prune_dead_minimized();
        if let Some(entry) = self.minimized_windows.pop() {
            tracing::info!("Restoring last minimized window id={} title=\"{}\"", entry.id, entry.title);
            self.activate_restored_window(entry);
            self.sync_minimized_ipc();
        }
    }

    fn init_dock_ipc(event_loop: &mut smithay::reexports::calloop::EventLoop<Self>) {
        use std::os::unix::net::UnixDatagram;
        use smithay::reexports::calloop::{generic::Generic, Interest, Mode, PostAction};

        let sock_path = Self::runtime_file_path("cedryu-ipc.sock");
        let _ = std::fs::remove_file(&sock_path);
        let sock = match UnixDatagram::bind(&sock_path) {
            Ok(s) => s,
            Err(e) => {
                tracing::warn!("Failed to bind Dock IPC socket {:?}: {e}", sock_path);
                return;
            }
        };
        let _ = sock.set_nonblocking(true);

        let _ = event_loop
            .handle()
            .insert_source(Generic::new(sock, Interest::READ, Mode::Level), |_, sock, state| {
                let mut buf = [0u8; 256];
                while let Ok(n) = sock.recv(&mut buf) {
                    let msg = String::from_utf8_lossy(&buf[..n]);
                    for line in msg.lines() {
                        let cmd = line.trim();
                        if cmd == "restore:last" {
                            state.restore_last_minimized();
                        } else if let Some(rest) = cmd.strip_prefix("restore:") {
                            if let Ok(id) = rest.trim().parse::<u64>() {
                                state.restore_minimized_by_id(id);
                            }
                        }
                    }
                }
                Ok(PostAction::Continue)
            });
    }
}
"""
if "pub fn restore_minimized_by_id(" not in st:
    st_new, n_rep = min_impl_pat.subn(new_min_impl, st, count=1)
    assert n_rep == 1, "ERROR: 找不到 src/state.rs 結尾的 minimize_window impl 區塊"
    st = st_new
    print("FIXED src/state.rs (added TSV exporter + UnixDatagram IPC restore_minimized_by_id)")
else:
    print("SKIP  src/state.rs (Dock IPC methods already present)")

assert st.count("{") == st.count("}"), "ERROR: src/state.rs 大括號不平衡"
open(state_p, "w", encoding="utf-8").write(st)

# --- C. src/main.rs: 在 event_loop tick 自動清理已自行退出的最小化視窗 ---
main_p = os.path.join(comp_dir, "src/main.rs")
mt = open(main_p, encoding="utf-8").read()
old_loop = """    event_loop.run(None, &mut state, move |_| {
        // Smallvil is running
    })?;"""
new_loop = """    event_loop.run(None, &mut state, move |st| {
        st.prune_dead_minimized();
    })?;"""
if old_loop in mt:
    mt = mt.replace(old_loop, new_loop, 1)
    open(main_p, "w", encoding="utf-8").write(mt)
    print("FIXED src/main.rs (auto-prune closed minimized windows in main loop)")
elif "prune_dead_minimized" in mt:
    print("SKIP  src/main.rs (prune_dead_minimized already wired)")
PYEOF

# 2. 更新 C 語言 Dock (c/cedryu-shell-bar/cedryu-shell-bar.c)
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
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>

#include "wlr-layer-shell-unstable-v1-client-protocol.h"

#define TOP_BAR_H 30
#define DOCK_BAR_H 86
#define DOCK_EXCL_H 64
#define BTN_LEFT 0x110
#define MAX_MIN_WINS 8
#define MAX_HITBOXES 24

typedef enum { MODE_TOP = 0, MODE_DOCK = 1 } BarMode;
typedef enum {
    ACT_NONE = 0,
    ACT_LAUNCHER,
    ACT_TERM,
    ACT_PANEL,
    ACT_MONITOR,
    ACT_FILES,
    ACT_POWER,
    ACT_RESTORE_BASE = 100
} ActionId;

typedef struct { double x, y, w, h; int action; } Hitbox;
typedef struct { uint64_t total; uint64_t idle; } CpuSample;
typedef struct {
    uint64_t id;
    char app_id[64];
    char title[128];
} MinWinItem;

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
    int hovered;
    Hitbox hits[MAX_HITBOXES];
    int hit_count;
    CpuSample prev_cpu;
    int cpu_pct;
    MinWinItem min_wins[MAX_MIN_WINS];
    int min_count;
    char min_sig[1024];
} BarState;

static void get_runtime_path(char *buf, size_t sz, const char *leaf) {
    const char *dir = getenv("XDG_RUNTIME_DIR");
    if (dir && dir[0]) {
        snprintf(buf, sz, "%s/%s", dir, leaf);
    } else {
        snprintf(buf, sz, "/run/user/%u/%s", (unsigned)getuid(), leaf);
    }
}

static void send_ipc_restore(uint64_t win_id) {
    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    get_runtime_path(addr.sun_path, sizeof(addr.sun_path), "cedryu-ipc.sock");
    int fd = socket(AF_UNIX, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    if (fd < 0) return;
    char msg[64];
    int n = snprintf(msg, sizeof(msg), "restore:%llu\n", (unsigned long long)win_id);
    if (n > 0) {
        (void)sendto(fd, msg, (size_t)n, MSG_DONTWAIT, (struct sockaddr *)&addr, sizeof(addr));
    }
    close(fd);
}

static bool poll_minimized_list(BarState *st) {
    char path[256];
    get_runtime_path(path, sizeof(path), "cedryu-minimized.tsv");
    FILE *f = fopen(path, "r");
    char sig[1024];
    sig[0] = '\0';
    size_t sig_used = 0;

    MinWinItem parsed[MAX_MIN_WINS];
    int cnt = 0;

    if (f) {
        char line[320];
        while (cnt < MAX_MIN_WINS && fgets(line, sizeof(line), f)) {
            size_t len = strlen(line);
            while (len > 0 && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = '\0';
            if (len == 0) continue;

            if (sig_used + len + 2 < sizeof(sig)) {
                memcpy(sig + sig_used, line, len);
                sig_used += len;
                sig[sig_used++] = '\n';
                sig[sig_used] = '\0';
            }

            char *tab1 = strchr(line, '\t');
            if (!tab1) continue;
            *tab1 = '\0';
            char *tab2 = strchr(tab1 + 1, '\t');
            const char *app_s = tab1 + 1;
            const char *title_s = "";
            if (tab2) {
                *tab2 = '\0';
                title_s = tab2 + 1;
            }
            unsigned long long id_val = strtoull(line, NULL, 10);
            if (id_val == 0) continue;
            parsed[cnt].id = (uint64_t)id_val;
            snprintf(parsed[cnt].app_id, sizeof(parsed[cnt].app_id), "%s", app_s[0] ? app_s : "app");
            snprintf(parsed[cnt].title, sizeof(parsed[cnt].title), "%s", title_s[0] ? title_s : parsed[cnt].app_id);
            cnt++;
        }
        fclose(f);
    }

    if (cnt == st->min_count && strcmp(sig, st->min_sig) == 0) {
        return false;
    }
    st->min_count = cnt;
    memcpy(st->min_wins, parsed, sizeof(MinWinItem) * (size_t)cnt);
    snprintf(st->min_sig, sizeof(st->min_sig), "%s", sig);
    if (st->hovered >= ACT_RESTORE_BASE + cnt) {
        st->hovered = ACT_NONE;
    }
    return true;
}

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

static void trigger_action(BarState *st, int act) {
    if (act >= ACT_RESTORE_BASE) {
        int idx = act - ACT_RESTORE_BASE;
        if (idx >= 0 && idx < st->min_count) {
            send_ipc_restore(st->min_wins[idx].id);
        }
        return;
    }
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

static void add_hitbox(BarState *st, double x, double y, double w, double h, int act) {
    if (st->hit_count < MAX_HITBOXES) st->hits[st->hit_count++] = (Hitbox){x, y, w, h, act};
}

static void draw_tooltip(cairo_t *cr, PangoLayout *layout, int bar_w, double center_x, double dock_y, const char *tip) {
    double tw = 0, th = 0;
    measure_text(layout, tip, &tw, &th);
    double tip_w = tw + 18.0, tip_h = 20.0;
    double tip_x = center_x - tip_w / 2.0, tip_y = dock_y - tip_h - 4.0;
    if (tip_x < 8.0) tip_x = 8.0;
    if (tip_x + tip_w > (double)bar_w - 8.0) tip_x = (double)bar_w - 8.0 - tip_w;
    rounded_rect(cr, tip_x, tip_y, tip_w, tip_h, 9.0);
    cairo_set_source_rgba(cr, 0.075, 0.105, 0.165, 0.92);
    cairo_fill_preserve(cr);
    cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.18);
    cairo_set_line_width(cr, 1.0);
    cairo_stroke(cr);
    draw_text(cr, layout, tip, tip_x + 9.0, tip_y + tip_h / 2.0, 0.96, 0.98, 1.0, 0.96);
}

static void draw_squircle_icon(cairo_t *cr, double x, double y, double sz,
                               double r1, double g1, double b1,
                               double r2, double g2, double b2,
                               bool hovered, int kind) {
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
    } else if (kind >= ACT_RESTORE_BASE) {
        /* 最小化視窗縮圖圖示：微縮圓角視窗框 + 標題列三圓點 + 青綠上升還原箭頭 */
        rounded_rect(cr, cx - 10.5, cy - 8.0, 21.0, 16.0, 3.2);
        cairo_set_source_rgba(cr, 0.95, 0.98, 1.0, 0.16);
        cairo_fill_preserve(cr);
        cairo_set_source_rgba(cr, 0.95, 0.98, 1.0, 0.88);
        cairo_set_line_width(cr, 1.5);
        cairo_stroke(cr);

        cairo_move_to(cr, cx - 10.0, cy - 3.2);
        cairo_line_to(cr, cx + 10.0, cy - 3.2);
        cairo_set_source_rgba(cr, 0.95, 0.98, 1.0, 0.45);
        cairo_set_line_width(cr, 1.0);
        cairo_stroke(cr);

        cairo_set_source_rgba(cr, 1.00, 0.38, 0.35, 0.95);
        cairo_arc(cr, cx + 6.8, cy - 5.6, 1.2, 0, 6.283185); cairo_fill(cr);
        cairo_set_source_rgba(cr, 0.16, 0.78, 0.25, 0.95);
        cairo_arc(cr, cx + 3.4, cy - 5.6, 1.2, 0, 6.283185); cairo_fill(cr);
        cairo_set_source_rgba(cr, 1.00, 0.74, 0.18, 0.95);
        cairo_arc(cr, cx + 0.0, cy - 5.6, 1.2, 0, 6.283185); cairo_fill(cr);

        cairo_set_source_rgba(cr, 0.38, 0.93, 0.82, 0.98);
        cairo_set_line_width(cr, 1.9);
        cairo_move_to(cr, cx - 3.8, cy + 3.2);
        cairo_line_to(cr, cx,       cy - 0.6);
        cairo_line_to(cr, cx + 3.8, cy + 3.2);
        cairo_stroke(cr);
        cairo_move_to(cr, cx, cy - 0.4);
        cairo_line_to(cr, cx, cy + 5.6);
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
    const int mc = st->min_count;
    const double min_extra = (mc > 0) ? (div_w + (double)mc * (icon_sz + icon_gap)) : 0.0;
    const double dock_w = pad_x * 2 + icon_sz * 6 + icon_gap * 4 + div_w + icon_gap + min_extra;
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

    typedef struct { int act; const char *tip; double r1,g1,b1,r2,g2,b2; } DockItem;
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
        if (i == 5 && mc == 0) {
            double dx = ix + div_w / 2.0 - icon_gap / 2.0;
            cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.16);
            cairo_set_line_width(cr, 1.0);
            cairo_move_to(cr, dx, dock_y + 12.0);
            cairo_line_to(cr, dx, dock_y + dock_h - 12.0);
            cairo_stroke(cr);
            ix += div_w;
        } else if (i == 5 && mc > 0) {
            double dx1 = ix + div_w / 2.0 - icon_gap / 2.0;
            cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.18);
            cairo_set_line_width(cr, 1.0);
            cairo_move_to(cr, dx1, dock_y + 12.0);
            cairo_line_to(cr, dx1, dock_y + dock_h - 12.0);
            cairo_stroke(cr);
            ix += div_w;

            for (int m = 0; m < mc; m++) {
                int m_act = ACT_RESTORE_BASE + m;
                bool m_hov = (st->hovered == m_act);
                double m_iy = dock_y + (dock_h - icon_sz) / 2.0 - (m_hov ? 3.5 : 0.0);
                draw_squircle_icon(cr, ix, m_iy, icon_sz,
                                   0.110, 0.220, 0.345,
                                   0.175, 0.365, 0.525,
                                   m_hov, m_act);
                if (m_hov) {
                    rounded_rect(cr, ix + icon_sz / 2.0 - 7.0, dock_y + dock_h - 4.5, 14.0, 2.6, 1.3);
                    cairo_set_source_rgba(cr, 0.38, 0.93, 0.82, 0.96);
                    cairo_fill(cr);

                    char tip_buf[192];
                    snprintf(tip_buf, sizeof(tip_buf), "還原：%s", st->min_wins[m].title);
                    draw_tooltip(cr, layout, w, ix + icon_sz / 2.0, dock_y, tip_buf);
                } else {
                    cairo_arc(cr, ix + icon_sz / 2.0, dock_y + dock_h - 3.6, 2.3, 0, 6.283185);
                    cairo_set_source_rgba(cr, 0.996, 0.737, 0.180, 0.95);
                    cairo_fill(cr);
                }
                add_hitbox(st, ix - 4.0, dock_y, icon_sz + 8.0, dock_h, m_act);
                ix += icon_sz + icon_gap;
            }

            double dx2 = ix + div_w / 2.0 - icon_gap / 2.0;
            cairo_set_source_rgba(cr, 1.0, 1.0, 1.0, 0.16);
            cairo_set_line_width(cr, 1.0);
            cairo_move_to(cr, dx2, dock_y + 12.0);
            cairo_line_to(cr, dx2, dock_y + dock_h - 12.0);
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
            draw_tooltip(cr, layout, w, ix + icon_sz / 2.0, dock_y, items[i].tip);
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

static int hit_test(BarState *st, double x, double y) {
    for (int i = 0; i < st->hit_count; i++) {
        Hitbox *hb = &st->hits[i];
        if (x >= hb->x && x <= hb->x + hb->w && y >= hb->y && y <= hb->y + hb->h) return hb->action;
    }
    return ACT_NONE;
}
static void ptr_enter(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf, wl_fixed_t sx, wl_fixed_t sy) {
    (void)p; (void)s; (void)sf; BarState *st = d;
    st->ptr_x = wl_fixed_to_double(sx); st->ptr_y = wl_fixed_to_double(sy);
    int h = hit_test(st, st->ptr_x, st->ptr_y);
    if (h != st->hovered) { st->hovered = h; st->needs_redraw = true; }
}
static void ptr_leave(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf) {
    (void)p; (void)s; (void)sf; BarState *st = d;
    if (st->hovered != ACT_NONE) { st->hovered = ACT_NONE; st->needs_redraw = true; }
}
static void ptr_motion(void *d, struct wl_pointer *p, uint32_t t, wl_fixed_t sx, wl_fixed_t sy) {
    (void)p; (void)t; BarState *st = d;
    st->ptr_x = wl_fixed_to_double(sx); st->ptr_y = wl_fixed_to_double(sy);
    int h = hit_test(st, st->ptr_x, st->ptr_y);
    if (h != st->hovered) { st->hovered = h; st->needs_redraw = true; }
}
static void ptr_button(void *d, struct wl_pointer *p, uint32_t s, uint32_t t, uint32_t btn, uint32_t state) {
    (void)p; (void)s; (void)t; BarState *st = d;
    if (btn == BTN_LEFT && state == WL_POINTER_BUTTON_STATE_PRESSED) {
        int act = hit_test(st, st->ptr_x, st->ptr_y);
        if (act != ACT_NONE) trigger_action(st, act);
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
    if (st.mode == MODE_DOCK) {
        (void)poll_minimized_list(&st);
    }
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
        } else {
            if (poll_minimized_list(&st)) {
                st.needs_redraw = true;
            }
        }
        if (st.needs_redraw && st.configured) draw_bar(&st);
        while (wl_display_prepare_read(st.display) != 0) wl_display_dispatch_pending(st.display);
        wl_display_flush(st.display);
        struct pollfd pfd = { .fd = wl_fd, .events = POLLIN };
        int timeout_ms = (st.mode == MODE_DOCK) ? 200 : 1000;
        if (poll(&pfd, 1, timeout_ms) > 0) {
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
echo "Wrote $BAR_DIR/cedryu-shell-bar.c"

# 3. 交叉編譯 C 語言 cedryu-shell-bar 並安裝至 overlay
export PKG_CONFIG="$PKGCONF"
export PKG_CONFIG_ALLOW_CROSS=1
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
export PKG_CONFIG_LIBDIR="$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig"

BAR_CFLAGS="$("$PKGCONF" --cflags wayland-client cairo pangocairo)"
BAR_LIBS="$("$PKGCONF" --libs wayland-client cairo pangocairo) -lm"

# shellcheck disable=SC2086
"$CC_TARGET" --sysroot="$SYSROOT" -O2 -Wall -Wextra \
  -I"$BAR_DIR" \
  $BAR_CFLAGS \
  "$BAR_DIR/cedryu-shell-bar.c" \
  "$BAR_DIR/wlr-layer-shell-unstable-v1-client-protocol.c" \
  "$BAR_DIR/xdg-shell-client-protocol.c" \
  -o "$BAR_DIR/cedryu-shell-bar" \
  $BAR_LIBS

install -Dm755 "$BAR_DIR/cedryu-shell-bar" "$OVL/usr/bin/cedryu-shell-bar"
"$STRIP_TARGET" "$OVL/usr/bin/cedryu-shell-bar"
echo "Built & stripped $OVL/usr/bin/cedryu-shell-bar"

# 4. 交叉編譯 Rust 合成器 cedryu-comp 並安裝至 overlay
cd "$COMP_DIR"
export CC_x86_64_unknown_linux_gnu="$CC_TARGET"
export AR_x86_64_unknown_linux_gnu="$AR_TARGET"
export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="$CC_TARGET"

cargo build --release --target x86_64-unknown-linux-gnu
install -Dm755 target/x86_64-unknown-linux-gnu/release/cedryu-comp "$OVL/usr/bin/cedryu-comp"
"$STRIP_TARGET" "$OVL/usr/bin/cedryu-comp"
echo "Built & stripped $OVL/usr/bin/cedryu-comp"

# 5. 重新打包 rootfs.erofs 並建立快照 v0.5.0-cedryu-dock-restore
cd "$BR"
make BR2_EXTERNAL="$EXT"
IMG="$BR/output/images/rootfs.erofs"
mkdir -p "$REL"
cp -f "$IMG" "$REL/"
tar --exclude='target' -czf "$REL/cedryu-comp-src.tar.gz" -C "$IND/rust" cedryu-comp
cp -f "$BAR_DIR/cedryu-shell-bar.c" "$REL/"
ls -lh --time-style=full-iso "$OVL/usr/bin/cedryu-comp" "$OVL/usr/bin/cedryu-shell-bar" "$IMG"
echo "PHASE 3 DOCK MINIMIZED RESTORE BUILT OK (v0.5.0)"
