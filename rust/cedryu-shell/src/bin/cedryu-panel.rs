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
