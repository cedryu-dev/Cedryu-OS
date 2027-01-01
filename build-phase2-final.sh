#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"

IND="$HOME/dev/cedryu-independent"
BR="$IND/buildroot"
EXT="$IND/br2-external"
OVL="$IND/overlay"
COMP_DIR="$IND/rust/cedryu-comp"
REL="$IND/releases/v0.3.0-cedryu-comp-baremetal"
SYSROOT="$BR/output/host/x86_64-buildroot-linux-gnu/sysroot"
CC_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc"
AR_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-gcc-ar"
STRIP_TARGET="$BR/output/host/bin/x86_64-buildroot-linux-gnu-strip"
PKGCONF="$BR/output/host/bin/pkgconf"

# 1. 鎖定 Cargo 實際使用的 Smithay checkout (0bb29c0)
SMITHAY_REV="$(python3 - "$COMP_DIR/Cargo.toml" "$COMP_DIR/Cargo.lock" <<'PYEOF'
import sys, re, os
for p in sys.argv[1:]:
    if not os.path.exists(p):
        continue
    txt = open(p, encoding="utf-8", errors="ignore").read()
    if p.endswith("Cargo.toml"):
        m = re.search(r'\[dependencies\.smithay\][^\[]*?rev\s*=\s*"([0-9a-f]+)"', txt, re.S)
        if m:
            print(m.group(1)[:7])
            break
    else:
        m = re.search(r'name\s*=\s*"smithay".*?source\s*=\s*"git\+[^"#]+#([0-9a-f]+)"', txt, re.S)
        if m:
            print(m.group(1)[:7])
            break
PYEOF
)"
echo "Cargo Smithay rev prefix: ${SMITHAY_REV:-unknown}"
SMITHAY_CHECKOUT="$(find "$HOME/.cargo/git/checkouts" -maxdepth 3 -type d -name "${SMITHAY_REV}*" 2>/dev/null | head -n1 || true)"
if [ -z "${SMITHAY_CHECKOUT:-}" ] || [ ! -d "${SMITHAY_CHECKOUT}/src" ]; then
  SMITHAY_CHECKOUT="$(find "$HOME/.cargo/git/checkouts" -maxdepth 4 -type d -name smallvil -exec dirname {} \; | sort | tail -n1)"
fi
echo "Using Smithay checkout: $SMITHAY_CHECKOUT"

# 2. 自動處理 delegate_dispatch2! 並修補 layer_shell.rs / main.rs / udev.rs
python3 - "$SMITHAY_CHECKOUT" "$COMP_DIR" <<'PYEOF'
import sys, os, re

checkout, comp_dir = sys.argv[1], sys.argv[2]

def dump_lines(rel_path, start, end):
    fp = os.path.join(checkout, rel_path)
    if not os.path.exists(fp):
        return
    print(f"=== {rel_path} ({start}-{end}) ===")
    lines = open(fp, encoding="utf-8", errors="ignore").readlines()
    for i in range(max(0, start - 1), min(end, len(lines))):
        print(f"{i+1}: {lines[i]}", end="")

def scan_delegate(root_dir, label):
    hits = []
    if not os.path.isdir(root_dir):
        return hits
    for dp, _, fns in os.walk(root_dir):
        for fn in fns:
            if not fn.endswith(".rs"):
                continue
            fp = os.path.join(dp, fn)
            for i, ln in enumerate(open(fp, encoding="utf-8", errors="ignore"), 1):
                if "delegate_dispatch2" in ln or (label == "cedryu-comp" and "delegate_" in ln):
                    hits.append((os.path.relpath(fp, root_dir), i, ln.rstrip()))
    if hits:
        print(f"=== delegate matches in {label} ===")
        for rel, i, ln in hits[:20]:
            print(f"  {rel}:{i}: {ln}")
    return hits

comp_hits = scan_delegate(os.path.join(comp_dir, "src"), "cedryu-comp")
scan_delegate(os.path.join(checkout, "smallvil/src"), "smallvil")
scan_delegate(os.path.join(checkout, "anvil/src"), "anvil")

has_dd2_in_comp = any("delegate_dispatch2" in ln for _, _, ln in comp_hits)
dd2_exported = False
for dp, dns, fns in os.walk(checkout):
    dns[:] = [d for d in dns if d not in (".git", "target")]
    for fn in fns:
        if not fn.endswith(".rs"):
            continue
        txt = open(os.path.join(dp, fn), encoding="utf-8", errors="ignore").read()
        if re.search(r"(pub\s+use\s+[A-Za-z0-9_:]*delegate_dispatch2|macro_rules!\s+delegate_dispatch2|fn\s+delegate_dispatch2)", txt):
            dd2_exported = True
            break
    if dd2_exported:
        break

print(f"has_dd2_in_comp={has_dd2_in_comp}, dd2_exported={dd2_exported}")

# 2a. 修補 src/handlers/layer_shell.rs (E0046 + E0432)
ls_p = os.path.join(comp_dir, "src/handlers/layer_shell.rs")
ls_txt = open(ls_p, encoding="utf-8").read()

if "fn decoration_destroyed" not in ls_txt:
    if "impl XdgDecorationHandler for Smallvil {" not in ls_txt:
        print("ERROR: cannot find impl XdgDecorationHandler for Smallvil")
        sys.exit(1)
    ls_txt = ls_txt.replace(
        "impl XdgDecorationHandler for Smallvil {",
        "impl XdgDecorationHandler for Smallvil {\n    fn decoration_destroyed(&mut self, _toplevel: ToplevelSurface) {}\n",
        1,
    )
    print("FIXED layer_shell.rs: added decoration_destroyed")
else:
    print("SKIP  layer_shell.rs: decoration_destroyed already present")

ls_txt = re.sub(r"^\s*delegate_layer_shell,\s*delegate_xdg_decoration,\s*\n", "", ls_txt, flags=re.M)
ls_txt = re.sub(r"\bdelegate_layer_shell\s*,\s*", "", ls_txt)
ls_txt = re.sub(r"\bdelegate_xdg_decoration\s*,\s*", "", ls_txt)
ls_txt = re.sub(r"^\s*(?:smithay::[A-Za-z0-9_:]*)?delegate_layer_shell!\s*\(\s*Smallvil\s*\)\s*;\s*\n?", "", ls_txt, flags=re.M)
ls_txt = re.sub(r"^\s*(?:smithay::[A-Za-z0-9_:]*)?delegate_xdg_decoration!\s*\(\s*Smallvil\s*\)\s*;\s*\n?", "", ls_txt, flags=re.M)

if has_dd2_in_comp:
    print("FIXED layer_shell.rs: removed obsolete macros (delegate_dispatch2! already in cedryu-comp)")
elif dd2_exported:
    if "delegate_dispatch2!(Smallvil);" not in ls_txt:
        ls_txt = ls_txt.rstrip() + "\n\nsmithay::delegate_dispatch2!(Smallvil);\n"
    print("FIXED layer_shell.rs: switched to smithay::delegate_dispatch2!(Smallvil);")
else:
    dump_lines("src/wayland/shell/wlr_layer/mod.rs", 25, 58)
    dump_lines("src/wayland/shell/xdg/decoration.rs", 75, 110)
    print("ERROR: 未找到 delegate_dispatch2 定義，請貼出上方文件段落")
    sys.exit(2)

open(ls_p, "w", encoding="utf-8").write(ls_txt)

# 2b. 修補 src/main.rs (E0425: bare_metal 作用域)
main_p = os.path.join(comp_dir, "src/main.rs")
mt = open(main_p, encoding="utf-8").read()
cond_expr = 'std::env::var_os("WAYLAND_DISPLAY").is_none() || std::env::args().any(|a| a == "--udev")'
if "bare_metal" in mt:
    mt = re.sub(
        r"let\s+bare_metal\s*=\s*std::env::var_os\(\"WAYLAND_DISPLAY\"\)\.is_none\(\)\s*\|\|\s*std::env::args\(\)\.any\(\|a\|\s*a\s*==\s*\"--udev\"\)\s*;\s*\n?",
        "",
        mt,
    )
    mt = re.sub(r"\bif\s+bare_metal\s*\{", f"if {cond_expr} {{", mt)
    mt = re.sub(r"\bbare_metal\b", f"({cond_expr})", mt)
    open(main_p, "w", encoding="utf-8").write(mt)
    print("FIXED main.rs: inlined bare_metal check")
else:
    print("SKIP  main.rs: already fixed")

# 2c. 修補 src/udev.rs (E0063: serial_number + E0061: cursor_size arg #8)
udev_p = os.path.join(comp_dir, "src/udev.rs")
ut = open(udev_p, encoding="utf-8").read()
changed = False
if "serial_number:" not in ut:
    ut = ut.replace("model: output_name,", 'model: output_name,\n            serial_number: "0".into(),', 1)
    changed = True
    print("FIXED udev.rs: added PhysicalProperties::serial_number")
else:
    print("SKIP  udev.rs: serial_number already present")
if "Size::<u32, smithay::utils::Buffer>::from" not in ut:
    old_arg = "        renderer_formats,\n        Some(gbm),"
    new_arg = (
        "        renderer_formats,\n"
        "        Size::<u32, smithay::utils::Buffer>::from((64, 64)),\n"
        "        Some(gbm),"
    )
    if old_arg not in ut:
        print("ERROR: udev.rs 找不到 DrmCompositor::new 的 renderer_formats/Some(gbm) 區塊")
        sys.exit(1)
    ut = ut.replace(old_arg, new_arg, 1)
    changed = True
    print("FIXED udev.rs: added cursor_size arg #8 (64x64)")
else:
    print("SKIP  udev.rs: cursor_size already present")
if changed:
    open(udev_p, "w", encoding="utf-8").write(ut)
PYEOF

# 3. 交叉編譯（0 錯誤才會改寫 cedryu-session）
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

# 4. 更新 cedryu-session 預設啟動純 Rust cedryu-comp（保留 niri / labwc 切換與無 3D 自動降級）
cat > "$OVL/usr/bin/cedryu-session" <<'EOF'
#!/bin/sh
UID_NUM="$(id -u)"
export XDG_RUNTIME_DIR="/run/user/${UID_NUM}"
mkdir -p "$XDG_RUNTIME_DIR"
chmod 0700 "$XDG_RUNTIME_DIR"

export XDG_SESSION_TYPE=wayland
[ -S /run/seatd.sock ] && export SEATD_SOCK=/run/seatd.sock

mkdir -p "$HOME/.config/niri" "$HOME/.config/labwc"
if [ ! -f "$HOME/.config/niri/.custom" ] && [ -f /etc/xdg/niri/config.kdl ]; then
  cp -f /etc/xdg/niri/config.kdl "$HOME/.config/niri/config.kdl"
fi
if [ ! -f "$HOME/.config/labwc/.custom" ]; then
  for f in rc.xml menu.xml environment autostart; do
    [ -f "/etc/xdg/labwc/$f" ] && cp -f "/etc/xdg/labwc/$f" "$HOME/.config/labwc/$f"
  done
  chmod 0755 "$HOME/.config/labwc/autostart" 2>/dev/null || true
fi

HAS_3D=1
if [ -f /sys/class/drm/card0/device/vendor ]; then
  VENDOR="$(cat /sys/class/drm/card0/device/vendor 2>/dev/null)"
  if [ "$VENDOR" = "0x1af4" ] || [ "$VENDOR" = "0x1234" ]; then
    if ! dmesg 2>/dev/null | grep -qiE 'virgl|\+virgl'; then
      HAS_3D=0
    fi
    export WLR_NO_HARDWARE_CURSORS=1
  fi
else
  HAS_3D=0
fi

WANT_WM="${CEDRYU_WM:-cedryu-comp}"
if [ "$WANT_WM" = "cedryu-comp" ] && [ -x /usr/bin/cedryu-comp ] && [ "$HAS_3D" = "1" ]; then
  export XDG_CURRENT_DESKTOP=cedryu-comp
  export RUST_LOG="${RUST_LOG:-info}"
  if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- /usr/bin/cedryu-comp --udev >/tmp/cedryu-comp.log 2>&1
  else
    exec /usr/bin/cedryu-comp --udev >/tmp/cedryu-comp.log 2>&1
  fi
elif [ "$WANT_WM" = "niri" ] && [ -x /usr/bin/niri ] && [ "$HAS_3D" = "1" ]; then
  export XDG_CURRENT_DESKTOP=niri
  if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- niri --session >/tmp/niri.log 2>&1
  else
    exec niri --session >/tmp/niri.log 2>&1
  fi
else
  [ "$HAS_3D" = "0" ] && export WLR_RENDERER=pixman
  export WLR_NO_HARDWARE_CURSORS=1
  export XDG_CURRENT_DESKTOP=labwc:wlroots
  echo "NOTE: fallback to labwc (WANT_WM=$WANT_WM, HAS_3D=$HAS_3D)" >/tmp/cedryu-comp.log
  if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- labwc >/tmp/labwc.log 2>&1
  else
    exec labwc >/tmp/labwc.log 2>&1
  fi
fi
EOF
chmod 0755 "$OVL/usr/bin/cedryu-session"

# 5. 重新打包 rootfs.erofs 並更新 v0.3.0 快照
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

echo "=== 驗證更新結果 ==="
grep -n 'WANT_WM=' "$OVL/usr/bin/cedryu-session" "$BR/output/target/usr/bin/cedryu-session"
ls -lh --time-style=full-iso "$OVL/usr/bin/cedryu-comp" "$BR/output/target/usr/bin/cedryu-comp" "$IMG" "$REL/rootfs.erofs"
echo "PHASE 2 CEDRYU-COMP BAREMETAL READY"
