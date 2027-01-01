#!/bin/sh
set -e
TARGET_DIR="$1"
KSRC="$HOME/dev/cedryu-kernel/linux-6.18.71"
KMOD_CACHE="$HOME/dev/cedryu-independent/.kmods-staged"

mkdir -p "$TARGET_DIR/data" "$TARGET_DIR/home/cedryu"
[ -f "$TARGET_DIR/etc/sudoers.d/cedryu" ] && chmod 0440 "$TARGET_DIR/etc/sudoers.d/cedryu"

KMOD_DIR=""
if [ -f "$KSRC/modules.order" ]; then
  KMOD_DIR="$KSRC"
else
  for d in "$HOME"/dev/cedryu-kernel/*; do
    if [ -f "$d/modules.order" ]; then
      KMOD_DIR="$d"
      break
    fi
  done
fi

if [ -n "$KMOD_DIR" ]; then
  if [ ! -d "$KMOD_CACHE/lib/modules" ]; then
    rm -rf "$KMOD_CACHE"
    mkdir -p "$KMOD_CACHE"
    env -i PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" HOME="$HOME" \
      make -C "$KMOD_DIR" INSTALL_MOD_PATH="$KMOD_CACHE" INSTALL_MOD_STRIP=1 modules_install >/dev/null
    rm -f "$KMOD_CACHE"/lib/modules/*/build "$KMOD_CACHE"/lib/modules/*/source
  fi
  mkdir -p "$TARGET_DIR/lib/modules"
  rsync -a --delete "$KMOD_CACHE/lib/modules/" "$TARGET_DIR/lib/modules/"
  echo "Synced kernel modules from $KMOD_DIR"
else
  echo "NOTE: No modules.order found; skipping modules_install (built-in drivers still work)"
fi

if [ -f "$TARGET_DIR/etc/inittab" ]; then
  sed -i '/^tty1::/d' "$TARGET_DIR/etc/inittab"
  echo 'tty1::respawn:/bin/login -f cedryu' >> "$TARGET_DIR/etc/inittab"
fi
