use std::env;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::time::{SystemTime, UNIX_EPOCH};

const MAX_UNDO_SNAPSHOTS: usize = 20;

#[derive(Debug, Clone, PartialEq, Eq)]
struct ImeConfig {
    language_mode: String,          // Trilingual | Bilingual
    vertical_candidate_list: bool,  // True | False
    auto_switch: bool,              // True | False
    autocomplete: bool,             // True | False
    typo_correction: bool,          // True | False
    smart_punctuation: bool,        // True | False
    smart_helpers: bool,            // True | False
    auto_spacing: bool,             // True | False
    quick_punctuation: bool,        // True | False
    page_size: u8,                  // 5..=9
    feedback_threshold: u8,         // 1..=5
    per_window_im_memory: bool,     // cedryu.toml only
}

impl Default for ImeConfig {
    fn default() -> Self {
        Self {
            language_mode: "Trilingual".to_string(),
            vertical_candidate_list: true,
            auto_switch: true,
            autocomplete: true,
            typo_correction: true,
            smart_punctuation: true,
            smart_helpers: true,
            auto_spacing: false,
            quick_punctuation: true,
            page_size: 9,
            feedback_threshold: 2,
            per_window_im_memory: true,
        }
    }
}

impl ImeConfig {
    fn from_toml(content: &str) -> Result<Self, String> {
        let mut cfg = Self::default();
        let mut in_ime = false;
        for (idx, raw_line) in content.lines().enumerate() {
            let line = strip_toml_comment(raw_line).trim();
            if line.is_empty() {
                continue;
            }
            if line.starts_with('[') && line.ends_with(']') {
                in_ime = line == "[ime]";
                continue;
            }
            if !in_ime {
                continue;
            }
            let Some((k, v)) = line.split_once('=') else {
                continue;
            };
            let key = k.trim();
            let val = v.trim().trim_matches('"');
            cfg.set_toml_key(key, val)
                .map_err(|e| format!("cedryu.toml line {}: {e}", idx + 1))?;
        }
        Ok(cfg)
    }

    fn set_toml_key(&mut self, key: &str, val: &str) -> Result<(), String> {
        match key {
            "language_mode" => match val {
                "Trilingual" | "Bilingual" => self.language_mode = val.to_string(),
                _ => {
                    return Err(format!(
                        "invalid language_mode '{val}' (expected 'Trilingual' or 'Bilingual')"
                    ))
                }
            },
            "vertical_candidate_list" => self.vertical_candidate_list = parse_bool(val)?,
            "auto_switch" => self.auto_switch = parse_bool(val)?,
            "autocomplete" => self.autocomplete = parse_bool(val)?,
            "typo_correction" => self.typo_correction = parse_bool(val)?,
            "smart_punctuation" => self.smart_punctuation = parse_bool(val)?,
            "smart_helpers" => self.smart_helpers = parse_bool(val)?,
            "auto_spacing" => self.auto_spacing = parse_bool(val)?,
            "quick_punctuation" => self.quick_punctuation = parse_bool(val)?,
            "page_size" => {
                let n: u8 = val
                    .parse()
                    .map_err(|_| format!("invalid page_size '{val}' (expected 5..=9)"))?;
                if !(5..=9).contains(&n) {
                    return Err(format!("page_size {n} out of range (expected 5..=9)"));
                }
                self.page_size = n;
            }
            "feedback_threshold" => {
                let n: u8 = val
                    .parse()
                    .map_err(|_| format!("invalid feedback_threshold '{val}' (expected 1..=5)"))?;
                if !(1..=5).contains(&n) {
                    return Err(format!(
                        "feedback_threshold {n} out of range (expected 1..=5)"
                    ));
                }
                self.feedback_threshold = n;
            }
            "per_window_im_memory" => self.per_window_im_memory = parse_bool(val)?,
            other => return Err(format!("unknown [ime] key '{other}'")),
        }
        Ok(())
    }

    /// 產生 Fcitx 5 用的扁平 Key=Value INI（無 [Section] 標頭，忽略 OpenSettingsApp）
    fn to_fcitx5_ini(&self) -> String {
        let b = |v: bool| if v { "True" } else { "False" };
        format!(
            "LanguageMode={}\n\
             VerticalCandidateList={}\n\
             AutoSwitchEnglish={}\n\
             EnableAutocomplete={}\n\
             EnableTypoCorrection={}\n\
             SmartPunctuation={}\n\
             SmartHelpers={}\n\
             AutoSpaceZhEn={}\n\
             EnableQuickPunctuation={}\n\
             CandidatePageSize={}\n\
             FeedbackThreshold={}\n",
            self.language_mode,
            b(self.vertical_candidate_list),
            b(self.auto_switch),
            b(self.autocomplete),
            b(self.typo_correction),
            b(self.smart_punctuation),
            b(self.smart_helpers),
            b(self.auto_spacing),
            b(self.quick_punctuation),
            self.page_size,
            self.feedback_threshold,
        )
    }

    /// 從 Fcitx 5 cedryu_type.conf 回讀 11 個持久化鍵（忽略 OpenSettingsApp）
    fn apply_from_fcitx5_ini(&mut self, ini: &str) -> Result<(), String> {
        for raw_line in ini.lines() {
            let line = raw_line.trim();
            if line.is_empty() || line.starts_with('#') || line.starts_with('[') {
                continue;
            }
            let Some((k, v)) = line.split_once('=') else {
                continue;
            };
            let key = k.trim();
            let val = v.trim();
            match key {
                "OpenSettingsApp" => continue,
                "LanguageMode" => self.set_toml_key("language_mode", val)?,
                "VerticalCandidateList" => self.set_toml_key("vertical_candidate_list", val)?,
                "AutoSwitchEnglish" => self.set_toml_key("auto_switch", val)?,
                "EnableAutocomplete" => self.set_toml_key("autocomplete", val)?,
                "EnableTypoCorrection" => self.set_toml_key("typo_correction", val)?,
                "SmartPunctuation" => self.set_toml_key("smart_punctuation", val)?,
                "SmartHelpers" => self.set_toml_key("smart_helpers", val)?,
                "AutoSpaceZhEn" => self.set_toml_key("auto_spacing", val)?,
                "EnableQuickPunctuation" => self.set_toml_key("quick_punctuation", val)?,
                "CandidatePageSize" => self.set_toml_key("page_size", val)?,
                "FeedbackThreshold" => self.set_toml_key("feedback_threshold", val)?,
                _ => continue,
            }
        }
        Ok(())
    }

    fn to_toml_section(&self) -> String {
        format!(
            "[ime]\n\
             language_mode = \"{}\"\n\
             vertical_candidate_list = {}\n\
             auto_switch = {}\n\
             autocomplete = {}\n\
             typo_correction = {}\n\
             smart_punctuation = {}\n\
             smart_helpers = {}\n\
             auto_spacing = {}\n\
             quick_punctuation = {}\n\
             page_size = {}\n\
             feedback_threshold = {}\n\
             per_window_im_memory = {}\n",
            self.language_mode,
            self.vertical_candidate_list,
            self.auto_switch,
            self.autocomplete,
            self.typo_correction,
            self.smart_punctuation,
            self.smart_helpers,
            self.auto_spacing,
            self.quick_punctuation,
            self.page_size,
            self.feedback_threshold,
            self.per_window_im_memory,
        )
    }
}

fn strip_toml_comment(line: &str) -> &str {
    let mut in_quotes = false;
    for (i, ch) in line.char_indices() {
        if ch == '"' {
            in_quotes = !in_quotes;
        } else if ch == '#' && !in_quotes {
            return &line[..i];
        }
    }
    line
}

fn parse_bool(val: &str) -> Result<bool, String> {
    match val {
        "true" | "True" => Ok(true),
        "false" | "False" => Ok(false),
        _ => Err(format!("invalid boolean '{val}' (expected true/false or True/False)")),
    }
}

fn replace_ime_section(toml: &str, new_section: &str) -> String {
    let mut out = String::new();
    let mut in_ime = false;
    let mut replaced = false;
    for line in toml.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with('[') && trimmed.ends_with(']') {
            if in_ime {
                in_ime = false;
            }
            if trimmed == "[ime]" {
                in_ime = true;
                replaced = true;
                out.push_str(new_section);
                continue;
            }
        }
        if !in_ime {
            out.push_str(line);
            out.push('\n');
        }
    }
    if !replaced {
        if !out.is_empty() && !out.ends_with("\n\n") {
            out.push('\n');
        }
        out.push_str(new_section);
    }
    out
}

fn xdg_config_home() -> PathBuf {
    if let Ok(v) = env::var("XDG_CONFIG_HOME") {
        if !v.is_empty() {
            return PathBuf::from(v);
        }
    }
    let home = env::var("HOME").unwrap_or_else(|_| "/tmp".to_string());
    PathBuf::from(home).join(".config")
}

fn xdg_state_home() -> PathBuf {
    if let Ok(v) = env::var("XDG_STATE_HOME") {
        if !v.is_empty() {
            return PathBuf::from(v);
        }
    }
    let home = env::var("HOME").unwrap_or_else(|_| "/tmp".to_string());
    PathBuf::from(home).join(".local/state")
}

fn fcitx_cedryu_conf_path() -> PathBuf {
    xdg_config_home().join("fcitx5/conf/cedryu_type.conf")
}

fn state_dir() -> PathBuf {
    xdg_state_home().join("cedryu")
}

fn last_applied_hash_path() -> PathBuf {
    state_dir().join("ime-last-applied.sha256")
}

fn undo_dir() -> PathBuf {
    state_dir().join("undo-ring")
}

fn cedryu_toml_read_path() -> PathBuf {
    if let Ok(p) = env::var("CEDRYU_CONFIG") {
        if !p.is_empty() {
            return PathBuf::from(p);
        }
    }
    let user_toml = xdg_config_home().join("cedryu/cedryu.toml");
    if user_toml.exists() {
        return user_toml;
    }
    PathBuf::from("/etc/cedryu/cedryu.toml")
}

fn cedryu_toml_write_path() -> PathBuf {
    if let Ok(p) = env::var("CEDRYU_CONFIG") {
        if !p.is_empty() {
            return PathBuf::from(p);
        }
    }
    let sys_toml = PathBuf::from("/etc/cedryu/cedryu.toml");
    if sys_toml.exists()
        && fs::OpenOptions::new().write(true).open(&sys_toml).is_ok()
    {
        return sys_toml;
    }
    xdg_config_home().join("cedryu/cedryu.toml")
}

/// 同目錄暫存檔 + fsync + 原子 rename
fn atomic_write(path: &Path, data: &[u8]) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)
            .map_err(|e| format!("failed to create dir {}: {e}", parent.display()))?;
    }
    let file_name = path
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("config");
    let tmp_name = format!(".{file_name}.tmp.{}", std::process::id());
    let tmp_path = path.with_file_name(tmp_name);
    {
        let mut f = fs::File::create(&tmp_path)
            .map_err(|e| format!("failed to create {}: {e}", tmp_path.display()))?;
        f.write_all(data)
            .map_err(|e| format!("failed to write {}: {e}", tmp_path.display()))?;
        f.sync_all()
            .map_err(|e| format!("failed to fsync {}: {e}", tmp_path.display()))?;
    }
    fs::rename(&tmp_path, path)
        .map_err(|e| format!("failed to rename {} -> {}: {e}", tmp_path.display(), path.display()))
}

fn reload_fcitx5() {
    match Command::new("fcitx5-remote").arg("-r").status() {
        Ok(st) if st.success() => {
            println!("Hot-reloaded Fcitx 5 (fcitx5-remote -r)");
        }
        Ok(st) => {
            eprintln!("WARN: fcitx5-remote -r exited with status {st} (is fcitx5 running?)");
        }
        Err(e) => {
            eprintln!("WARN: could not invoke fcitx5-remote -r: {e}");
        }
    }
}

fn save_undo_snapshot(reason: &str, toml_path: &Path, conf_path: &Path) -> Result<PathBuf, String> {
    let dir = undo_dir();
    fs::create_dir_all(&dir).map_err(|e| format!("failed to create undo dir: {e}"))?;
    let ts = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let snap = dir.join(format!("{ts:020}"));
    fs::create_dir_all(&snap).map_err(|e| format!("failed to create snapshot dir: {e}"))?;

    let meta = format!(
        "reason={reason}\ntoml_path={}\nconf_path={}\n",
        toml_path.display(),
        conf_path.display()
    );
    atomic_write(&snap.join("meta.txt"), meta.as_bytes())?;

    if toml_path.exists() {
        let bytes = fs::read(toml_path)
            .map_err(|e| format!("failed to snapshot {}: {e}", toml_path.display()))?;
        atomic_write(&snap.join("cedryu.toml"), &bytes)?;
    }
    if conf_path.exists() {
        let bytes = fs::read(conf_path)
            .map_err(|e| format!("failed to snapshot {}: {e}", conf_path.display()))?;
        atomic_write(&snap.join("cedryu_type.conf"), &bytes)?;
    }

    prune_undo_ring(&dir);
    Ok(snap)
}

fn prune_undo_ring(dir: &Path) {
    let Ok(rd) = fs::read_dir(dir) else { return };
    let mut entries: Vec<PathBuf> = rd
        .filter_map(|e| e.ok().map(|x| x.path()))
        .filter(|p| p.is_dir())
        .collect();
    entries.sort();
    if entries.len() > MAX_UNDO_SNAPSHOTS {
        let drop_n = entries.len() - MAX_UNDO_SNAPSHOTS;
        for old in entries.into_iter().take(drop_n) {
            let _ = fs::remove_dir_all(old);
        }
    }
}

fn cmd_undo() -> Result<(), String> {
    let dir = undo_dir();
    let rd = fs::read_dir(&dir).map_err(|_| "no undo snapshots available".to_string())?;
    let mut entries: Vec<PathBuf> = rd
        .filter_map(|e| e.ok().map(|x| x.path()))
        .filter(|p| p.is_dir())
        .collect();
    entries.sort();
    let Some(latest) = entries.pop() else {
        return Err("no undo snapshots available".to_string());
    };

    let meta = fs::read_to_string(latest.join("meta.txt"))
        .map_err(|e| format!("corrupt snapshot metadata: {e}"))?;
    let mut toml_path = cedryu_toml_write_path();
    let mut conf_path = fcitx_cedryu_conf_path();
    let mut reason = String::new();
    for line in meta.lines() {
        if let Some(v) = line.strip_prefix("toml_path=") {
            toml_path = PathBuf::from(v);
        } else if let Some(v) = line.strip_prefix("conf_path=") {
            conf_path = PathBuf::from(v);
        } else if let Some(v) = line.strip_prefix("reason=") {
            reason = v.to_string();
        }
    }

    let snap_toml = latest.join("cedryu.toml");
    if snap_toml.exists() {
        let bytes = fs::read(&snap_toml).map_err(|e| format!("failed to read snapshot toml: {e}"))?;
        atomic_write(&toml_path, &bytes)?;
    } else if toml_path != Path::new("/etc/cedryu/cedryu.toml") && toml_path.exists() {
        let _ = fs::remove_file(&toml_path);
    }

    let snap_conf = latest.join("cedryu_type.conf");
    if snap_conf.exists() {
        let bytes = fs::read(&snap_conf).map_err(|e| format!("failed to read snapshot conf: {e}"))?;
        atomic_write(&conf_path, &bytes)?;
        let hash = sha256_hex(&bytes);
        let _ = atomic_write(&last_applied_hash_path(), hash.as_bytes());
    } else if conf_path.exists() {
        let _ = fs::remove_file(&conf_path);
        let _ = fs::remove_file(last_applied_hash_path());
    }

    let _ = fs::remove_dir_all(&latest);
    reload_fcitx5();
    println!("Undo succeeded (reverted: {reason})");
    Ok(())
}

fn check_gui_drift(conf_path: &Path) -> Result<bool, String> {
    if !conf_path.exists() {
        return Ok(false);
    }
    let hash_file = last_applied_hash_path();
    if !hash_file.exists() {
        return Ok(false);
    }
    let recorded = fs::read_to_string(&hash_file)
        .map_err(|e| format!("failed to read hash state: {e}"))?;
    let current_bytes = fs::read(conf_path)
        .map_err(|e| format!("failed to read {}: {e}", conf_path.display()))?;
    let current = sha256_hex(&current_bytes);
    Ok(recorded.trim() != current)
}

fn cmd_ime_apply(force: bool) -> Result<(), String> {
    let read_toml = cedryu_toml_read_path();
    let write_toml = cedryu_toml_write_path();
    let conf_path = fcitx_cedryu_conf_path();

    if !force && check_gui_drift(&conf_path)? {
        return Err(format!(
            "drift detected: {} was modified externally (e.g., via cedryu-settings GUI).\n\
             Run 'cedryu-ctl ime pull' to import GUI changes into cedryu.toml, or\n\
             run 'cedryu-ctl ime apply --force' to overwrite (old GUI config is still saved to undo ring).",
            conf_path.display()
        ));
    }

    let toml_text = fs::read_to_string(&read_toml)
        .map_err(|e| format!("failed to read {}: {e}", read_toml.display()))?;
    let cfg = ImeConfig::from_toml(&toml_text)?;
    let ini = cfg.to_fcitx5_ini();

    save_undo_snapshot("ime-apply", &write_toml, &conf_path)?;
    atomic_write(&conf_path, ini.as_bytes())?;
    atomic_write(&last_applied_hash_path(), sha256_hex(ini.as_bytes()).as_bytes())?;
    reload_fcitx5();
    println!("Applied [ime] -> {}", conf_path.display());
    Ok(())
}

fn cmd_ime_set(key: &str, val: &str, force: bool) -> Result<(), String> {
    let read_toml = cedryu_toml_read_path();
    let write_toml = cedryu_toml_write_path();
    let conf_path = fcitx_cedryu_conf_path();

    if !force && check_gui_drift(&conf_path)? {
        return Err(format!(
            "drift detected in {} (edited via GUI). Run 'cedryu-ctl ime pull' first or pass '--force'.",
            conf_path.display()
        ));
    }

    let base_toml = if read_toml.exists() {
        fs::read_to_string(&read_toml)
            .map_err(|e| format!("failed to read {}: {e}", read_toml.display()))?
    } else {
        "[system]\nedition = \"cedryu-os\"\nversion = \"0.1.0\"\n".to_string()
    };

    let mut cfg = ImeConfig::from_toml(&base_toml)?;
    cfg.set_toml_key(key, val)?;

    save_undo_snapshot(&format!("ime-set {key}={val}"), &write_toml, &conf_path)?;

    let updated_toml = replace_ime_section(&base_toml, &cfg.to_toml_section());
    atomic_write(&write_toml, updated_toml.as_bytes())?;

    let ini = cfg.to_fcitx5_ini();
    atomic_write(&conf_path, ini.as_bytes())?;
    atomic_write(&last_applied_hash_path(), sha256_hex(ini.as_bytes()).as_bytes())?;
    reload_fcitx5();
    println!("Updated {key} = {val} in {} and synced {}", write_toml.display(), conf_path.display());
    Ok(())
}

fn cmd_ime_pull() -> Result<(), String> {
    let read_toml = cedryu_toml_read_path();
    let write_toml = cedryu_toml_write_path();
    let conf_path = fcitx_cedryu_conf_path();

    let ini = fs::read_to_string(&conf_path)
        .map_err(|e| format!("failed to read {}: {e}", conf_path.display()))?;
    let base_toml = if read_toml.exists() {
        fs::read_to_string(&read_toml)
            .map_err(|e| format!("failed to read {}: {e}", read_toml.display()))?
    } else {
        "[system]\nedition = \"cedryu-os\"\nversion = \"0.1.0\"\n".to_string()
    };

    let mut cfg = ImeConfig::from_toml(&base_toml)?;
    cfg.apply_from_fcitx5_ini(&ini)?;

    save_undo_snapshot("ime-pull", &write_toml, &conf_path)?;
    let updated_toml = replace_ime_section(&base_toml, &cfg.to_toml_section());
    atomic_write(&write_toml, updated_toml.as_bytes())?;
    atomic_write(&last_applied_hash_path(), sha256_hex(ini.as_bytes()).as_bytes())?;
    println!("Pulled GUI config from {} -> {}", conf_path.display(), write_toml.display());
    Ok(())
}

fn forward_cedryu_type_ctl(args: &[String]) -> Result<(), String> {
    let st = Command::new("/usr/bin/cedryu-type-ctl")
        .args(args)
        .status()
        .map_err(|e| format!("failed to invoke /usr/bin/cedryu-type-ctl: {e}"))?;
    if st.success() {
        Ok(())
    } else {
        Err(format!("cedryu-type-ctl exited with {st}"))
    }
}

/// Pure-Rust SHA-256（零外部相依）
fn sha256_hex(data: &[u8]) -> String {
    const K: [u32; 64] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ];
    let mut h: [u32; 8] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ];
    let bit_len = (data.len() as u64).wrapping_mul(8);
    let mut msg = data.to_vec();
    msg.push(0x80);
    while (msg.len() % 64) != 56 {
        msg.push(0);
    }
    msg.extend_from_slice(&bit_len.to_be_bytes());

    for chunk in msg.chunks_exact(64) {
        let mut w = [0u32; 64];
        for i in 0..16 {
            w[i] = u32::from_be_bytes([
                chunk[4 * i],
                chunk[4 * i + 1],
                chunk[4 * i + 2],
                chunk[4 * i + 3],
            ]);
        }
        for i in 16..64 {
            let s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3);
            let s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10);
            w[i] = w[i - 16].wrapping_add(s0).wrapping_add(w[i - 7]).wrapping_add(s1);
        }
        let [mut a, mut b, mut c, mut d, mut e, mut f, mut g, mut hh] = h;
        for i in 0..64 {
            let s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25);
            let ch = (e & f) ^ ((!e) & g);
            let t1 = hh.wrapping_add(s1).wrapping_add(ch).wrapping_add(K[i]).wrapping_add(w[i]);
            let s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22);
            let maj = (a & b) ^ (a & c) ^ (b & c);
            let t2 = s0.wrapping_add(maj);
            hh = g;
            g = f;
            f = e;
            e = d.wrapping_add(t1);
            d = c;
            c = b;
            b = a;
            a = t1.wrapping_add(t2);
        }
        let v = [a, b, c, d, e, f, g, hh];
        for i in 0..8 {
            h[i] = h[i].wrapping_add(v[i]);
        }
    }
    h.iter().map(|x| format!("{x:08x}")).collect()
}

fn print_help() {
    println!(
        "cedryu-ctl (Cedryu OS v0.1.0 Control Plane)\n\
         \n\
         USAGE:\n\
         \tcedryu-ctl undo\n\
         \tcedryu-ctl ime apply [--force]\n\
         \tcedryu-ctl ime set <key> <value> [--force]\n\
         \tcedryu-ctl ime pull\n\
         \tcedryu-ctl ime <gui|enable|snippets|words|doctor|reset-learning>\n"
    );
}

fn run() -> Result<(), String> {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.is_empty() || args[0] == "-h" || args[0] == "--help" {
        print_help();
        return Ok(());
    }
    match args[0].as_str() {
        "undo" => cmd_undo(),
        "ime" => {
            if args.len() < 2 {
                print_help();
                return Ok(());
            }
            match args[1].as_str() {
                "apply" => {
                    let force = args.iter().any(|a| a == "--force");
                    cmd_ime_apply(force)
                }
                "set" => {
                    if args.len() < 4 {
                        return Err("usage: cedryu-ctl ime set <key> <value> [--force]".to_string());
                    }
                    let force = args.iter().any(|a| a == "--force");
                    cmd_ime_set(&args[2], &args[3], force)
                }
                "pull" => cmd_ime_pull(),
                "gui" | "enable" | "snippets" | "words" | "doctor" | "reset-learning" => {
                    forward_cedryu_type_ctl(&args[1..])
                }
                other => Err(format!("unknown ime subcommand '{other}'")),
            }
        }
        other => Err(format!("unknown command '{other}' (run --help)")),
    }
}

fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("cedryu-ctl: error: {e}");
            ExitCode::FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_sha256_empty_and_abc() {
        assert_eq!(
            sha256_hex(b""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        );
        assert_eq!(
            sha256_hex(b"abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn test_roundtrip_11_keys_and_ignore_open_settings() {
        let mut cfg = ImeConfig::default();
        cfg.set_toml_key("language_mode", "Bilingual").unwrap();
        cfg.set_toml_key("auto_spacing", "true").unwrap();
        cfg.set_toml_key("page_size", "7").unwrap();
        cfg.set_toml_key("feedback_threshold", "4").unwrap();

        let ini = cfg.to_fcitx5_ini();
        assert!(!ini.contains('['));
        assert!(ini.contains("LanguageMode=Bilingual\n"));
        assert!(ini.contains("AutoSpaceZhEn=True\n"));
        assert!(ini.contains("CandidatePageSize=7\n"));
        assert!(ini.contains("FeedbackThreshold=4\n"));
        assert!(!ini.contains("OpenSettingsApp"));

        let mut parsed = ImeConfig::default();
        let with_ui_btn = format!("{ini}OpenSettingsApp=\n");
        parsed.apply_from_fcitx5_ini(&with_ui_btn).unwrap();
        assert_eq!(parsed, cfg);
    }

    #[test]
    fn test_validation_rejects_invalid_values() {
        let mut cfg = ImeConfig::default();
        assert!(cfg.set_toml_key("language_mode", "bilingual").is_err());
        assert!(cfg.set_toml_key("page_size", "4").is_err());
        assert!(cfg.set_toml_key("page_size", "10").is_err());
        assert!(cfg.set_toml_key("feedback_threshold", "0").is_err());
        assert!(cfg.set_toml_key("feedback_threshold", "6").is_err());
    }
}
