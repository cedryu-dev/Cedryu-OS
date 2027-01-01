#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

IND="$HOME/dev/cedryu-independent"
BR="$IND/buildroot"
EXT="$IND/br2-external"
OVL="$IND/overlay"
COMP_DIR="$IND/rust/cedryu-comp"
REL="$IND/releases/v0.2.0-cedryu-comp"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
AR_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc-ar"
STRIP_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip"
PKGCONF="$BR/output/host/bin/pkgconf"

python3 - "$COMP_DIR/src/main.rs" <<'PYEOF'
import sys, re

path = sys.argv[1]
txt = open(path, encoding="utf-8").read()

if "cedryu_ensure_runtime_dir" in txt:
    print("SKIP  src/main.rs (already patched)")
else:
    helper = (
        "\nfn cedryu_ensure_runtime_dir() {\n"
        "    use std::os::unix::fs::PermissionsExt;\n"
        "    if matches!(std::env::var_os(\"XDG_RUNTIME_DIR\"), Some(v) if !v.is_empty()) {\n"
        "        return;\n"
        "    }\n"
        "    let uid = unsafe { libc::geteuid() };\n"
        "    let dir = std::path::PathBuf::from(format!(\"/run/user/{uid}\"));\n"
        "    if std::fs::create_dir_all(&dir).is_ok() {\n"
        "        let _ = std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700));\n"
        "        std::env::set_var(\"XDG_RUNTIME_DIR\", &dir);\n"
        "    }\n"
        "}\n"
    )
    m = re.search(r'(?m)^fn\s+main\s*\([^)]*\)[^{]*\{', txt)
    if not m:
        print("ERROR: 找不到 fn main() 函式簽名，請貼出 src/main.rs 前 40 行")
        sys.exit(1)
    insert_pos = m.end()
    txt = txt[:insert_pos] + "\n    cedryu_ensure_runtime_dir();\n" + txt[insert_pos:] + "\n" + helper
    open(path, "w", encoding="utf-8").write(txt)
    print("FIXED src/main.rs (added cedryu_ensure_runtime_dir)")
PYEOF

FOOT_CFG="$OVL/etc/xdg/foot/foot.ini"
if [ -f "$FOOT_CFG" ] && grep -q '^preferred=client' "$FOOT_CFG"; then
  sed -i 's|^preferred=client|preferred=server|' "$FOOT_CFG"
  echo "FIXED foot.ini (preferred=server)"
fi

cd "$COMP_DIR"
export PKG_CONFIG="$PKGCONF"
export PKG_CONFIG_ALLOW_CROSS=1
export PKG_CONFIG_SYSROOT_DIR="$SYSROOT"
export PKG_CONFIG_LIBDIR="$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig"
export CC_x86_64_unknown_linux_gnu="$CC_TARGET"
export AR_x86_64_unknown_linux_gnu="$AR_TARGET"
export CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER="$CC_TARGET"

cargo build --release --target x86_64-unknown-linux-gnu
install -Dm755 target/x86_64-unknown-linux-gnu/release/cedryu-comp "$OVL/usr/bin/cedryu-comp"
"$STRIP_TARGET" "$OVL/usr/bin/cedryu-comp"

cd "$BR"
make BR2_EXTERNAL="$EXT"
IMG="$BR/output/images/rootfs.erofs"
FSCK_EROFS="$(command -v fsck.erofs || find "$BR/output/host" -maxdepth 2 -name fsck.erofs -type f 2>/dev/null | head -n1 || true)"
if [ -n "$FSCK_EROFS" ]; then
  "$FSCK_EROFS" "$IMG" && echo "EROFS CHECK OK"
fi
mkdir -p "$REL"
cp -f "$IMG" "$REL/"
tar --exclude='target' -czf "$REL/cedryu-comp-src.tar.gz" -C "$IND/rust" cedryu-comp
ls -lh "$OVL/usr/bin/cedryu-comp" "$REL/rootfs.erofs"
echo "CEDRYU-COMP RUNTIME PATCH OK"
