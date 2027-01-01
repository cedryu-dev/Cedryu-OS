#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH

IND="$HOME/dev/cedryu-independent"
OVL="$IND/overlay"
BR="$IND/buildroot"
EXT="$IND/br2-external"
REL="$IND/releases/v0.2.0-obsidian-labwc"

python3 - "$OVL/etc/init.d/S15cedryu-storage" "$OVL/etc/xdg/labwc/rc.xml" "$OVL/etc/xdg/labwc/menu.xml" <<'PYEOF'
import sys, xml.etree.ElementTree as ET

s15_path, rc_path, menu_path = sys.argv[1:4]

with open(s15_path, "r", encoding="utf-8") as f:
    s15 = f.read()
old_swap = 'swapon -p 100 /dev/zram0 >>"$LOG" 2>&1 || swapon /dev/zram0 >>"$LOG" 2>&1'
new_swap = 'swapon /dev/zram0 >>"$LOG" 2>&1'
if old_swap in s15:
    s15 = s15.replace(old_swap, new_swap)
    with open(s15_path, "w", encoding="utf-8") as f:
        f.write(s15)
    print("FIXED S15cedryu-storage (removed -p 100)")
else:
    print("SKIP  S15cedryu-storage (already clean)")

with open(rc_path, "r", encoding="utf-8") as f:
    rc = f.read()
rc_new = (
    rc.replace("<layout>icon:iconify,max,close</layout>", "<layout>menu:iconify,max,close</layout>")
      .replace("<range>10</range>", '<range inner="10" outer="10" />')
)
if rc_new != rc:
    with open(rc_path, "w", encoding="utf-8") as f:
        f.write(rc_new)
    print("FIXED rc.xml (menu layout + range inner/outer)")
else:
    print("SKIP  rc.xml (already updated)")

for p in (rc_path, menu_path):
    ET.parse(p)
    print(f"XML OK: {p}")
PYEOF

RCXML_C="$(ls -1 "$BR"/output/build/labwc-*/src/config/rcxml.c 2>/dev/null | head -n1 || true)"
if [ -n "$RCXML_C" ]; then
  echo "=== labwc windowSwitcher 語法段落（rcxml.c） ==="
  sed -n '1315,1350p' "$RCXML_C"
fi

cd "$BR"
make BR2_EXTERNAL="$EXT"
fsck.erofs "$BR/output/images/rootfs.erofs" && echo "EROFS CLEAN OK"

mkdir -p "$REL"
cp -f "$BR/output/images/rootfs.erofs" "$REL/"
cp -f "$HOME/dev/cedryu-os/work/boot-x86_64/vmlinuz" "$REL/"
make BR2_EXTERNAL="$EXT" savedefconfig BR2_DEFCONFIG="$REL/cedryu_obsidian_defconfig"

tar --exclude='rust/*/target' -czf "$REL/cedryu-obsidian-sources.tar.gz" -C "$IND" \
  br2-external overlay c rust users.table post-build-cedryu.sh run-cedryu-ultimate.sh

ls -lh "$REL/"
