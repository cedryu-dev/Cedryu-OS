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

SMITHAY_CHECKOUT="$(find "$HOME/.cargo/git/checkouts" -maxdepth 4 -type d -name smallvil -exec dirname {} \; | sort | tail -n1)"
echo "Smithay checkout: $SMITHAY_CHECKOUT"

python3 - "$SMITHAY_CHECKOUT" "$IND" "$COMP_DIR" <<'PYEOF'
import sys, os, re, glob

checkout, ind, comp_dir = sys.argv[1], sys.argv[2], sys.argv[3]

# 0. 印出 DrmCompositor::new 簽名 (lines 1120-1142) 方便核對參數順序
drm_mod = os.path.join(checkout, "src/backend/drm/compositor/mod.rs")
if os.path.exists(drm_mod):
    lines = open(drm_mod, encoding="utf-8", errors="ignore").readlines()
    print("=== DrmCompositor::new (lines 1120-1142) ===")
    for i in range(1119, min(1142, len(lines))):
        print(f"{i+1}: {lines[i]}", end="")

def find_delegate_macro(mod_rel_patterns, keyword_re, fallback_roots):
    use_hits = []
    inv_hits = []
    for root in fallback_roots:
        if not os.path.isdir(root):
            continue
        for dp, _, fns in os.walk(root):
            for fn in fns:
                if not fn.endswith(".rs"):
                    continue
                fp = os.path.join(dp, fn)
                try:
                    txt = open(fp, encoding="utf-8", errors="ignore").read()
                except OSError:
                    continue
                for m in re.finditer(r"\b(smithay::[A-Za-z0-9_:]*delegate[A-Za-z0-9_]*)\s*!", txt):
                    p = m.group(1)
                    if re.search(keyword_re, p, re.I):
                        inv_hits.append((p, fp))
                for m in re.finditer(r"use\s+(smithay::[A-Za-z0-9_:]*delegate[A-Za-z0-9_]*)\s*;", txt):
                    p = m.group(1)
                    if re.search(keyword_re, p, re.I):
                        use_hits.append((p, fp))
                for m in re.finditer(r"use\s+(smithay(?:::[A-Za-z0-9_]+)*)::\{([^}]+)\}\s*;", txt, re.S):
                    prefix, inner = m.group(1), m.group(2)
                    for item in inner.split(","):
                        name = item.strip().split(" as ")[0].strip()
                        if name.startswith("delegate") and re.search(keyword_re, name, re.I):
                            use_hits.append((f"{prefix}::{name}", fp))

    for p, fp in inv_hits + use_hits:
        shown = os.path.relpath(fp, ind) if fp.startswith(ind) else fp
        print(f"Found usage ({keyword_re}): {p}  in {shown}")
    if inv_hits:
        return inv_hits[0][0]
    if use_hits:
        return use_hits[0][0]

    def_hits = []
    for pat in mod_rel_patterns:
        for fp in glob.glob(os.path.join(checkout, pat)):
            txt = open(fp, encoding="utf-8", errors="ignore").read()
            rel = os.path.relpath(fp, os.path.join(checkout, "src"))
            mod_parts = rel[:-3].split(os.sep)
            if mod_parts[-1] == "mod":
                mod_parts = mod_parts[:-1]
            mod_path = "smithay::" + "::".join(mod_parts)
            for m in re.finditer(r"pub\s+use\s+[A-Za-z0-9_:]*?(delegate_[A-Za-z0-9_]+)(?:\s+as\s+(delegate_[A-Za-z0-9_]+))?\s*;", txt):
                name = m.group(2) or m.group(1)
                if re.search(keyword_re, name, re.I):
                    def_hits.append((f"{mod_path}::{name}", fp, "pub_use"))
            lines = txt.splitlines()
            for idx, ln in enumerate(lines):
                m = re.search(r"macro_rules!\s+(delegate_[A-Za-z0-9_]+)", ln)
                if m:
                    name = m.group(1)
                    prev = "\n".join(lines[max(0, idx - 6):idx])
                    is_exported = "#[macro_export]" in prev
                    full = f"smithay::{name}" if is_exported else f"{mod_path}::{name}"
                    if re.search(keyword_re, name, re.I):
                        def_hits.append((full, fp, "macro_export" if is_exported else "local"))
            for idx, ln in enumerate(lines):
                m = re.search(r"\bpub\s+macro\s+(delegate_[A-Za-z0-9_]+)", ln)
                if m:
                    name = m.group(1)
                    if re.search(keyword_re, name, re.I):
                        def_hits.append((f"{mod_path}::{name}", fp, "pub_macro"))

    for full, fp, kind in def_hits:
        print(f"Found def ({kind}): {full}  in {fp}")
    if def_hits:
        def_hits.sort(key=lambda x: {"macro_export": 0, "pub_use": 1, "pub_macro": 2, "local": 3}[x[2]])
        return def_hits[0][0]
    return None

fallback_roots = [
    os.path.join(checkout, "anvil/src"),
    os.path.join(checkout, "smallvil/src"),
    os.path.join(ind, "rust/niri-src/src"),
]

ls_path = find_delegate_macro(
    ["src/wayland/shell/wlr_layer/*.rs", "src/wayland/shell/wlr_layer.rs"],
    r"layer",
    fallback_roots,
)
dec_path = find_delegate_macro(
    ["src/wayland/shell/xdg/decoration*.rs", "src/wayland/shell/xdg/decoration/*.rs"],
    r"decoration",
    fallback_roots,
)

# 1. 修補 src/handlers/layer_shell.rs (E0046 + E0432)
ls_rs_p = os.path.join(comp_dir, "src/handlers/layer_shell.rs")
ls_txt = open(ls_rs_p, encoding="utf-8").read()

if "fn decoration_destroyed" not in ls_txt:
    anchor = "impl XdgDecorationHandler for Smallvil {"
    if anchor in ls_txt:
        ls_txt = ls_txt.replace(
            anchor,
            anchor + "\n    fn decoration_destroyed(&mut self, _toplevel: ToplevelSurface) {}\n",
            1,
        )
        print("FIXED src/handlers/layer_shell.rs (added decoration_destroyed)")
    else:
        print("ERROR: cannot find impl XdgDecorationHandler for Smallvil")
        sys.exit(1)
else:
    print("SKIP  src/handlers/layer_shell.rs (decoration_destroyed already present)")

if not ls_path or not dec_path:
    print(f"WARN: Auto-resolve incomplete: layer_shell={ls_path}, xdg_decoration={dec_path}")
    for pat in [
        "src/wayland/shell/wlr_layer/*.rs",
        "src/wayland/shell/xdg/decoration*.rs",
        "src/wayland/shell/xdg/decoration/*.rs",
    ]:
        for fp in glob.glob(os.path.join(checkout, pat)):
            for i, ln in enumerate(open(fp, encoding="utf-8", errors="ignore"), 1):
                if "delegate" in ln or "macro_rules" in ln or "macro_export" in ln:
                    print(f"  {fp}:{i}: {ln.rstrip()}")
    open(ls_rs_p, "w", encoding="utf-8").write(ls_txt)
    sys.exit(2)

ls_txt = re.sub(r"^\s*delegate_layer_shell,\s*delegate_xdg_decoration,\s*\n", "", ls_txt, flags=re.M)
ls_txt = re.sub(r"\bdelegate_layer_shell\s*,\s*", "", ls_txt)
ls_txt = re.sub(r"\bdelegate_xdg_decoration\s*,\s*", "", ls_txt)

ls_txt = re.sub(
    r"\b(?:smithay::[A-Za-z0-9_:]*delegate[A-Za-z0-9_]*layer[A-Za-z0-9_]*|delegate_layer_shell)!\s*\(\s*Smallvil\s*\)\s*;",
    f"{ls_path}!(Smallvil);",
    ls_txt,
)
ls_txt = re.sub(
    r"\b(?:smithay::[A-Za-z0-9_:]*delegate[A-Za-z0-9_]*decoration[A-Za-z0-9_]*|delegate_xdg_decoration)!\s*\(\s*Smallvil\s*\)\s*;",
    f"{dec_path}!(Smallvil);",
    ls_txt,
)

open(ls_rs_p, "w", encoding="utf-8").write(ls_txt)
print(f"FIXED src/handlers/layer_shell.rs ({ls_path}!, {dec_path}!)")

# 2. 修補 src/main.rs (E0425: bare_metal 作用域)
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
    print("FIXED src/main.rs (inlined bare_metal check in both scopes)")
else:
    print("SKIP  src/main.rs (already fixed)")

# 3. 修補 src/udev.rs (E0063: serial_number + E0061: cursor_size arg #8)
udev_p = os.path.join(comp_dir, "src/udev.rs")
ut = open(udev_p, encoding="utf-8").read()
changed_udev = False

if "serial_number:" not in ut:
    old_pp = "model: output_name,"
    new_pp = 'model: output_name,\n            serial_number: "0".into(),'
    if old_pp in ut:
        ut = ut.replace(old_pp, new_pp, 1)
        changed_udev = True
        print("FIXED src/udev.rs (added PhysicalProperties::serial_number)")
    else:
        print("ERROR: cannot find `model: output_name,` in src/udev.rs")
        sys.exit(1)
else:
    print("SKIP  src/udev.rs (serial_number already present)")

if "Size::<u32, smithay::utils::Buffer>::from" not in ut:
    old_arg = "        renderer_formats,\n        Some(gbm),"
    new_arg = (
        "        renderer_formats,\n"
        "        Size::<u32, smithay::utils::Buffer>::from((64, 64)),\n"
        "        Some(gbm),"
    )
    if old_arg in ut:
        ut = ut.replace(old_arg, new_arg, 1)
        changed_udev = True
        print("FIXED src/udev.rs (added cursor_size arg #8: Size<u32, Buffer>(64, 64))")
    else:
        print("ERROR: cannot find DrmCompositor::new `renderer_formats, Some(gbm),` in src/udev.rs")
        sys.exit(1)
else:
    print("SKIP  src/udev.rs (cursor_size arg #8 already present)")

if changed_udev:
    open(udev_p, "w", encoding="utf-8").write(ut)
PYEOF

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
ls -lh "$OVL/usr/bin/cedryu-comp"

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
ls -lh "$REL/"
echo "PHASE 2 CEDRYU-COMP BAREMETAL + LAYER-SHELL BUILT OK"
