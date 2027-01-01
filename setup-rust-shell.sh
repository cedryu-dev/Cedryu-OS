#!/usr/bin/env bash
set -euo pipefail
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

sudo apt update && sudo apt install -y fonts-jetbrains-mono fonts-wqy-microhei python3

cd "$HOME/dev/cedryu-os"
cargo build --release -p cedryu-ctl --target x86_64-unknown-linux-musl
install -Dm755 target/x86_64-unknown-linux-musl/release/cedryu-ctl \
  "$HOME/dev/cedryu-independent/overlay/usr/bin/cedryu-ctl"
strip "$HOME/dev/cedryu-independent/overlay/usr/bin/cedryu-ctl" || true

SHELL_CRATE="$HOME/dev/cedryu-independent/rust/cedryu-shell"
mkdir -p "$SHELL_CRATE/src/bin"

cat > "$SHELL_CRATE/Cargo.toml" <<'EOF'
[package]
name = "cedryu-shell"
version = "0.2.0"
edition = "2021"

[workspace]

[[bin]]
name = "cedryu-bar"
path = "src/bin/cedryu-bar.rs"

[[bin]]
name = "cedryu-panel"
path = "src/bin/cedryu-panel.rs"

[profile.release]
opt-level = "z"
lto = true
codegen-units = 1
panic = "abort"
strip = true
EOF

cat > "$SHELL_CRATE/src/bin/cedryu-bar.rs" <<'EOF'
use std::fs;
use std::io::{self, BufRead, Write};
use std::net::UdpSocket;
use std::process::Command;
use std::sync::mpsc;
use std::thread;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

#[derive(Clone, Copy, Default)]
struct CpuSample {
    total: u64,
    idle: u64,
}

fn read_cpu_sample() -> CpuSample {
    let Ok(content) = fs::read_to_string("/proc/stat") else {
        return CpuSample::default();
    };
    let Some(first) = content.lines().next() else {
        return CpuSample::default();
    };
    let nums: Vec<u64> = first
        .split_whitespace()
        .skip(1)
        .filter_map(|v| v.parse::<u64>().ok())
        .collect();
    if nums.len() < 4 {
        return CpuSample::default();
    }
    let total: u64 = nums.iter().sum();
    let idle = nums[3] + nums.get(4).copied().unwrap_or(0);
    CpuSample { total, idle }
}

fn read_mem_status() -> (u64, u64, bool) {
    let Ok(content) = fs::read_to_string("/proc/meminfo") else {
        return (0, 0, false);
    };
    let (mut mt, mut ma, mut st) = (0u64, 0u64, 0u64);
    for line in content.lines() {
        let mut parts = line.split_whitespace();
        let Some(key) = parts.next() else { continue };
        let val = parts.next().and_then(|v| v.parse::<u64>().ok()).unwrap_or(0);
        match key {
            "MemTotal:" => mt = val,
            "MemAvailable:" => ma = val,
            "SwapTotal:" => st = val,
            _ => {}
        }
    }
    (mt.saturating_sub(ma) / 1024, mt / 1024, st > 0)
}

fn read_storage_badge() -> (String, &'static str) {
    let Ok(mounts) = fs::read_to_string("/proc/mounts") else {
        return ("FS:?".to_string(), "#e0b46b");
    };
    let (mut root_ro, mut data_rw) = (false, false);
    for line in mounts.lines() {
        let p: Vec<&str> = line.split_whitespace().collect();
        if p.len() < 4 {
            continue;
        }
        if p[1] == "/" && p[2] == "erofs" && p[3].split(',').any(|o| o == "ro") {
            root_ro = true;
        }
        if p[1] == "/data" && p[3].split(',').any(|o| o == "rw") {
            data_rw = true;
        }
    }
    match (root_ro, data_rw) {
        (true, true) => ("EROFS:RO · DATA:RW".to_string(), "#6eb5ae"),
        (true, false) => ("EROFS:RO · TMPFS".to_string(), "#e0b46b"),
        _ => ("ROOT:CHECK".to_string(), "#e06c75"),
    }
}

fn detect_ipv4() -> Option<String> {
    let sock = UdpSocket::bind("0.0.0.0:0").ok()?;
    if sock.connect("1.1.1.1:53").is_err() {
        sock.connect("10.0.2.2:53").ok()?;
    }
    let s = sock.local_addr().ok()?.ip().to_string();
    if s == "0.0.0.0" || s.starts_with("127.") {
        None
    } else {
        Some(s)
    }
}

fn format_taipei_clock() -> String {
    let secs = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs() as i64)
        .unwrap_or(0);
    let local = secs + 8 * 3600;
    let days = local.div_euclid(86400);
    let rem = local.rem_euclid(86400);
    let (hour, minute) = (rem / 3600, (rem % 3600) / 60);
    let wdays = ["週日", "週一", "週二", "週三", "週四", "週五", "週六"];
    let wday = wdays[(days + 4).rem_euclid(7) as usize];

    let z = days + 719468;
    let era = (if z >= 0 { z } else { z - 146096 }) / 146097;
    let doe = z - era * 146097;
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
    let mut y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    if m <= 2 {
        y += 1;
    }
    let _ = y;
    format!("{m:02}-{d:02} {wday} {hour:02}:{minute:02}")
}

fn json_escape(input: &str) -> String {
    let mut out = String::with_capacity(input.len() + 4);
    for ch in input.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push(' '),
            '\r' => {}
            c => out.push(c),
        }
    }
    out
}

fn block_json(name: &str, text: &str, fg: &str, bg: &str, border: &str) -> String {
    let esc = json_escape(text);
    format!(
        "{{\"name\":\"{name}\",\"full_text\":\"{esc}\",\"color\":\"{fg}\",\"background\":\"{bg}\",\"border\":\"{border}\",\"border_top\":1,\"border_bottom\":1,\"border_left\":1,\"border_right\":1,\"separator\":false,\"separator_block_width\":8}}"
    )
}

fn spawn_detached(cmd: &str) {
    let _ = Command::new("sh").arg("-c").arg(cmd).spawn();
}

fn handle_click(line: &str) {
    if line.contains("\"name\":\"launcher\"") {
        spawn_detached(
            "wmenu-run -i -p 'Cedryu › ' -f 'JetBrains Mono 10.5' -N 11151c -n d8dee9 -M 19202b -m 6eb5ae -S 6eb5ae -s 11151c >/dev/null 2>&1 &",
        );
    } else if line.contains("\"name\":\"term\"") {
        spawn_detached("foot >/dev/null 2>&1 &");
    } else if line.contains("\"name\":\"power\"") {
        spawn_detached(
            "swaymsg '[app_id=\"cedryu-panel\"] kill' >/dev/null 2>&1; foot --app-id=cedryu-panel -T 'Cedryu Power' /usr/bin/cedryu-panel --power >/dev/null 2>&1 &",
        );
    } else if line.contains("\"name\":\"brand\"")
        || line.contains("\"name\":\"storage\"")
        || line.contains("\"name\":\"sys\"")
        || line.contains("\"name\":\"net\"")
    {
        spawn_detached(
            "swaymsg '[app_id=\"cedryu-panel\"] kill' >/dev/null 2>&1; foot --app-id=cedryu-panel -T 'Cedryu Control Center' /usr/bin/cedryu-panel >/dev/null 2>&1 &",
        );
    }
}

fn main() {
    let mut stdout = io::stdout().lock();
    let _ = writeln!(stdout, "{{\"version\":1,\"click_events\":true}}\n[");
    let _ = stdout.flush();

    let (tx, rx) = mpsc::channel::<String>();
    thread::spawn(move || {
        let stdin = io::stdin();
        for line in stdin.lock().lines().map_while(Result::ok) {
            let trimmed = line.trim().trim_start_matches(',').trim().to_string();
            if trimmed.starts_with('{') {
                let _ = tx.send(trimmed);
            }
        }
    });

    let mut prev_cpu = read_cpu_sample();
    thread::sleep(Duration::from_millis(120));

    loop {
        let cur_cpu = read_cpu_sample();
        let dt = cur_cpu.total.saturating_sub(prev_cpu.total);
        let di = cur_cpu.idle.saturating_sub(prev_cpu.idle);
        let cpu_pct = if dt > 0 {
            ((dt.saturating_sub(di)) * 100) / dt
        } else {
            0
        };
        prev_cpu = cur_cpu;

        let (used_mb, _total_mb, has_zram) = read_mem_status();
        let zram_tag = if has_zram { "+Z" } else { "" };
        let sys_color = if cpu_pct >= 85 { "#e0b46b" } else { "#d8dee9" };
        let (storage_txt, storage_col) = read_storage_badge();

        let (net_txt, net_col) = match detect_ipv4() {
            Some(ip) => (format!(" NET {ip} "), "#6eb5ae"),
            None => (" OFFLINE ".to_string(), "#e06c75"),
        };

        let clock_txt = format!(" {} ", format_taipei_clock());
        let sys_txt = format!(" CPU {cpu_pct:>2}% · RAM {used_mb}M{zram_tag} ");
        let stor_fmt = format!(" {storage_txt} ");

        let blocks = [
            block_json("brand", " ◆ CEDRYU ", "#0f131a", "#6eb5ae", "#6eb5ae"),
            block_json("launcher", " ⊞ 啟動 ", "#d8dee9", "#19202b", "#2a3546"),
            block_json("term", " >_ 終端 ", "#d8dee9", "#19202b", "#2a3546"),
            block_json("storage", &stor_fmt, storage_col, "#161c26", "#263142"),
            block_json("sys", &sys_txt, sys_color, "#161c26", "#263142"),
            block_json("net", &net_txt, net_col, "#161c26", "#263142"),
            block_json("clock", &clock_txt, "#d8dee9", "#19202b", "#2a3546"),
            block_json("power", " ⏻ ", "#0f131a", "#e0b46b", "#e0b46b"),
        ];

        let _ = writeln!(stdout, "[{}],", blocks.join(","));
        let _ = stdout.flush();

        match rx.recv_timeout(Duration::from_secs(2)) {
            Ok(click_line) => {
                handle_click(&click_line);
                while let Ok(more) = rx.try_recv() {
                    handle_click(&more);
                }
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => thread::sleep(Duration::from_secs(2)),
        }
    }
}
EOF

cat > "$SHELL_CRATE/src/bin/cedryu-panel.rs" <<'EOF'
use std::env;
use std::fs;
use std::io::{self, Read, Write};
use std::net::UdpSocket;
use std::process::Command;

struct RawTermGuard;

impl RawTermGuard {
    fn enter() -> Self {
        let _ = Command::new("stty").args(["-icanon", "-echo"]).status();
        print!("\x1b[?25l");
        let _ = io::stdout().flush();
        Self
    }
}

impl Drop for RawTermGuard {
    fn drop(&mut self) {
        print!("\x1b[?25h\x1b[0m");
        let _ = io::stdout().flush();
        let _ = Command::new("stty").arg("sane").status();
    }
}

fn read_first_line(path: &str) -> String {
    fs::read_to_string(path)
        .ok()
        .and_then(|s| s.lines().next().map(|l| l.trim().to_string()))
        .unwrap_or_else(|| "unknown".to_string())
}

fn uptime_human() -> String {
    let raw = read_first_line("/proc/uptime");
    let secs = raw
        .split_whitespace()
        .next()
        .and_then(|v| v.parse::<f64>().ok())
        .unwrap_or(0.0) as u64;
    format!("{:02}h {:02}m {:02}s", secs / 3600, (secs % 3600) / 60, secs % 60)
}

fn mem_and_swap() -> (u64, u64, u64, u64) {
    let Ok(text) = fs::read_to_string("/proc/meminfo") else {
        return (0, 1, 0, 0);
    };
    let (mut mt, mut ma, mut st, mut sf) = (0u64, 0u64, 0u64, 0u64);
    for line in text.lines() {
        let mut p = line.split_whitespace();
        let Some(k) = p.next() else { continue };
        let v = p.next().and_then(|x| x.parse::<u64>().ok()).unwrap_or(0);
        match k {
            "MemTotal:" => mt = v,
            "MemAvailable:" => ma = v,
            "SwapTotal:" => st = v,
            "SwapFree:" => sf = v,
            _ => {}
        }
    }
    (
        mt.saturating_sub(ma) / 1024,
        (mt / 1024).max(1),
        st.saturating_sub(sf) / 1024,
        st / 1024,
    )
}

fn mount_summary() -> (String, String) {
    let Ok(mounts) = fs::read_to_string("/proc/mounts") else {
        return ("unknown".into(), "not mounted".into());
    };
    let mut root = "unknown".to_string();
    let mut data = "未掛載 (tmpfs 無狀態模式)".to_string();
    for line in mounts.lines() {
        let p: Vec<&str> = line.split_whitespace().collect();
        if p.len() >= 4 {
            if p[1] == "/" {
                root = format!("{} ({})", p[2], p[3].split(',').next().unwrap_or("ro"));
            } else if p[1] == "/data" {
                data = format!("{} on {} ({})", p[0], p[2], p[3].split(',').next().unwrap_or("rw"));
            }
        }
    }
    (root, data)
}

fn detect_ip() -> String {
    UdpSocket::bind("0.0.0.0:0")
        .ok()
        .and_then(|s| {
            if s.connect("1.1.1.1:53").is_err() {
                s.connect("10.0.2.2:53").ok()?;
            }
            s.local_addr().ok().map(|a| a.ip().to_string())
        })
        .unwrap_or_else(|| "OFFLINE".to_string())
}

fn bar_meter(used: u64, total: u64, width: usize) -> String {
    let filled = if total > 0 {
        ((used as usize) * width / (total as usize)).min(width)
    } else {
        0
    };
    let mut s = String::from("\x1b[38;2;110;181;174m");
    for _ in 0..filled {
        s.push('━');
    }
    s.push_str("\x1b[38;2;45;57;75m");
    for _ in filled..width {
        s.push('─');
    }
    s.push_str("\x1b[0m");
    s
}

fn render_dashboard(power_focus: bool, status_msg: &str) {
    let kr = read_first_line("/proc/sys/kernel/osrelease");
    let up = uptime_human();
    let (mu, mt, su, st) = mem_and_swap();
    let (root_fs, data_fs) = mount_summary();
    let ip = detect_ip();

    let (teal, amber, muted, fg, red, rst) = (
        "\x1b[38;2;110;181;174m",
        "\x1b[38;2;224;180;107m",
        "\x1b[38;2;132;148;170m",
        "\x1b[38;2;216;222;233m",
        "\x1b[38;2;224;108;117m",
        "\x1b[0m",
    );

    print!("\x1b[2J\x1b[H\n");
    println!("  {teal}◆ CEDRYU OS 0.2.0{rst}  {muted}—  Zero-Distro Rust Control Center{rst}");
    println!("  {muted}──────────────────────────────────────────────────────────────{rst}");
    println!("  {muted}內核版本   :{rst} {fg}{kr}{rst}   {muted}運行時間:{rst} {fg}{up}{rst}");
    println!("  {muted}根檔案系統 :{rst} {teal}{root_fs}{rst}");
    println!("  {muted}持久資料碟 :{rst} {fg}{data_fs}{rst}");
    println!("  {muted}網路位址   :{rst} {teal}{ip}{rst}");
    println!(
        "  {muted}記憶體     :{rst} {}  {fg}{mu:>4} / {mt} MiB{rst}",
        bar_meter(mu, mt, 24)
    );
    if st > 0 {
        println!(
            "  {muted}ZRAM 交換區:{rst} {}  {fg}{su:>4} / {st} MiB{rst}",
            bar_meter(su, st, 24)
        );
    } else {
        println!("  {muted}ZRAM 交換區:{rst} {muted}未啟用{rst}");
    }
    println!("  {muted}──────────────────────────────────────────────────────────────{rst}");

    if power_focus {
        println!("  {amber}電源管理模式 — 請按對應按鍵執行：{rst}");
    } else {
        println!("  {fg}快捷操作（單鍵直達）：{rst}");
    }
    println!("    {teal}[1]{rst} {fg}開啟新終端機 (foot){rst}         {teal}[2]{rst} {fg}應用程式啟動器 (wmenu){rst}");
    println!("    {teal}[3]{rst} {fg}重新取得 DHCP 網路{rst}          {teal}[4]{rst} {fg}同步寫入資料碟 (sync){rst}");
    println!("    {amber}[R]{rst} {fg}重新啟動系統 (Reboot){rst}       {red}[P]{rst} {fg}安全關機 (Poweroff){rst}");
    println!("    {muted}[空白鍵] 重新整理狀態             [Q] 關閉控制中心{rst}");

    if !status_msg.is_empty() {
        println!("\n  {amber}▸ {status_msg}{rst}");
    }
    let _ = io::stdout().flush();
}

fn main() {
    let power_focus = env::args().any(|a| a == "--power");
    let _guard = RawTermGuard::enter();
    let mut msg = String::new();
    let mut stdin = io::stdin();
    let mut buf = [0u8; 1];

    loop {
        render_dashboard(power_focus, &msg);
        msg.clear();
        if stdin.read(&mut buf).unwrap_or(0) == 0 {
            break;
        }
        match buf[0] {
            b'q' | b'Q' => break,
            b'1' => {
                let _ = Command::new("sh").args(["-c", "foot >/dev/null 2>&1 &"]).spawn();
                break;
            }
            b'2' => {
                let _ = Command::new("sh")
                    .args([
                        "-c",
                        "wmenu-run -i -p 'Cedryu › ' -f 'JetBrains Mono 10.5' -N 11151c -n d8dee9 -M 19202b -m 6eb5ae -S 6eb5ae -s 11151c >/dev/null 2>&1 &",
                    ])
                    .spawn();
                break;
            }
            b'3' => {
                let _ = Command::new("sh")
                    .args(["-c", "sudo udhcpc -n -q -i eth0 >/dev/null 2>&1"])
                    .status();
                msg = "已向 eth0 重新請求 DHCP 位址".to_string();
            }
            b'4' => {
                let _ = Command::new("sync").status();
                msg = "已完成檔案系統快取同步 (sync)".to_string();
            }
            b'r' | b'R' => {
                let _ = Command::new("sh").args(["-c", "sudo /sbin/reboot || /sbin/reboot"]).spawn();
                break;
            }
            b'p' | b'P' => {
                let _ = Command::new("sh").args(["-c", "sudo /sbin/poweroff || /sbin/poweroff"]).spawn();
                break;
            }
            _ => {}
        }
    }
}
EOF

cd "$SHELL_CRATE"
cargo build --release --target x86_64-unknown-linux-musl
install -Dm755 target/x86_64-unknown-linux-musl/release/cedryu-bar \
  "$HOME/dev/cedryu-independent/overlay/usr/bin/cedryu-bar"
install -Dm755 target/x86_64-unknown-linux-musl/release/cedryu-panel \
  "$HOME/dev/cedryu-independent/overlay/usr/bin/cedryu-panel"
ls -lh "$HOME/dev/cedryu-independent/overlay/usr/bin/cedryu-"*
