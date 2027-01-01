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
