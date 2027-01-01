#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
IND="$HOME/dev/cedryu-independent"
OVL="$IND/overlay"
BR="$IND/buildroot"

rm -rf "$IND/.kmods-staged"

cat > "$IND/post-build-cedryu.sh" <<'EOF'
#!/bin/sh
set -e
TARGET_DIR="$1"
KSRC="$HOME/dev/cedryu-kernel/linux-6.18.71"
KMOD_CACHE="$HOME/dev/cedryu-independent/.kmods-staged"

mkdir -p "$TARGET_DIR/data" "$TARGET_DIR/home/cedryu"
[ -f "$TARGET_DIR/etc/sudoers.d/cedryu" ] && chmod 0440 "$TARGET_DIR/etc/sudoers.d/cedryu"

if [ -f "$KSRC/.config" ] && grep -q '=m$' "$KSRC/.config"; then
  if [ ! -d "$KMOD_CACHE/lib/modules" ]; then
    rm -rf "$KMOD_CACHE"
    mkdir -p "$KMOD_CACHE"
    env -i PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" HOME="$HOME" \
      make -C "$KSRC" INSTALL_MOD_PATH="$KMOD_CACHE" INSTALL_MOD_STRIP=1 modules_install >/dev/null
    rm -f "$KMOD_CACHE"/lib/modules/*/build "$KMOD_CACHE"/lib/modules/*/source
  fi
  mkdir -p "$TARGET_DIR/lib/modules"
  rsync -a --delete "$KMOD_CACHE/lib/modules/" "$TARGET_DIR/lib/modules/"
fi

if [ -f "$TARGET_DIR/etc/inittab" ]; then
  sed -i '/^tty1::/d' "$TARGET_DIR/etc/inittab"
  echo 'tty1::respawn:/bin/login -f cedryu' >> "$TARGET_DIR/etc/inittab"
fi
EOF
chmod 0755 "$IND/post-build-cedryu.sh"

cat > "$OVL/etc/init.d/S95cedryu-runtime" <<'EOF'
#!/bin/sh
case "$1" in
  start)
    UID_C="$(id -u cedryu 2>/dev/null)"
    GID_C="$(id -g cedryu 2>/dev/null)"
    if [ -n "$UID_C" ] && [ -n "$GID_C" ]; then
      mkdir -p "/run/user/${UID_C}"
      chown "${UID_C}:${GID_C}" "/run/user/${UID_C}"
      chmod 0700 "/run/user/${UID_C}"
    fi
    if [ ! -S /run/seatd.sock ] && command -v seatd >/dev/null 2>&1; then
      rm -f /run/seatd.sock
      seatd -g video >/tmp/seatd.log 2>&1 &
      sleep 1
    elif [ -S /run/seatd.sock ]; then
      chgrp video /run/seatd.sock 2>/dev/null || true
    fi
    ;;
esac
exit 0
EOF
chmod 0755 "$OVL/etc/init.d/S95cedryu-runtime"

cd "$BR"
make
ls -lh output/images/rootfs.erofs
fsck.erofs output/images/rootfs.erofs && echo "EROFS ULTIMATE OK"

SIZE_BYTES="$(stat -c%s output/images/rootfs.erofs)"
echo "New rootfs.erofs size: ${SIZE_BYTES} bytes"
if [ "$SIZE_BYTES" -gt 10485760 ]; then
  cp -f output/images/rootfs.erofs "$IND/releases/v0.2.0-ultimate/"
  echo "UPDATED releases/v0.2.0-ultimate/rootfs.erofs"
else
  echo "ERROR: rootfs.erofs 仍小於 10MB，未更新 releases 備份"
  exit 1
fi
