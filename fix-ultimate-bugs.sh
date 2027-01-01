#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH
IND="$HOME/dev/cedryu-independent"
OVL="$IND/overlay"
BR="$IND/buildroot"

# 1. 讓 Buildroot glibc 產生 en_US.UTF-8 locale（解決 foot invalid locale）
cd "$BR"
grep -vE '^(# )?(BR2_GENERATE_LOCALE|BR2_ENABLE_LOCALE_PURGE|BR2_ENABLE_LOCALE_WHITELIST)( |=)' .config > .config.tmp
cat >> .config.tmp <<'EOF'
BR2_GENERATE_LOCALE="en_US.UTF-8"
# BR2_ENABLE_LOCALE_PURGE is not set
EOF
mv .config.tmp .config
make olddefconfig

# 2. 修正 cedryu-desktop.sh：不依賴不存在的 locale 指令，改直接檢查 locale 檔案
cat > "$OVL/etc/profile.d/cedryu-desktop.sh" <<'EOF'
#!/bin/sh
export TZ=Asia/Taipei
if [ -f /usr/lib/locale/locale-archive ] || [ -d /usr/lib/locale/en_US.utf8 ]; then
  export LANG=en_US.UTF-8
elif [ -d /usr/lib/locale/C.utf8 ]; then
  export LANG=C.UTF-8
else
  export LANG=C
fi
if [ -z "$WAYLAND_DISPLAY" ] && [ "$(tty 2>/dev/null)" = "/dev/tty1" ]; then
  echo "Starting Cedryu OS Wayland Desktop..."
  if ! /usr/bin/cedryu-session; then
    echo "Wayland session exited. Check /tmp/sway.log"
  fi
fi
EOF
chmod 0755 "$OVL/etc/profile.d/cedryu-desktop.sh"

# 3. 遮罩 eudev 網卡改名規則，永久保持 eth0（避免變 enx525400123456 導致 DHCP 超時）
mkdir -p "$OVL/etc/udev/rules.d"
ln -sfn /dev/null "$OVL/etc/udev/rules.d/80-net-name-slot.rules"

# 4. 修正 S15cedryu-storage 的 zram 啟動邏輯（避免重複寫 disksize，且相容 BusyBox swapon 不支援 -p）
cat > "$OVL/etc/init.d/S15cedryu-storage" <<'EOF'
#!/bin/sh
LOG=/tmp/cedryu-storage.log
case "$1" in
  start)
    modprobe zram 2>/dev/null || true
    if [ -e /sys/block/zram0/disksize ] && ! grep -q zram0 /proc/swaps 2>/dev/null; then
      if [ "$(cat /sys/block/zram0/disksize 2>/dev/null)" = "0" ]; then
        echo 536870912 > /sys/block/zram0/disksize 2>>"$LOG" || true
      fi
      mkswap /dev/zram0 >>"$LOG" 2>&1 || true
      swapon -p 100 /dev/zram0 >>"$LOG" 2>&1 || swapon /dev/zram0 >>"$LOG" 2>&1 || true
    fi
    mkdir -p /data
    modprobe ext4 2>/dev/null || true
    if [ -b /dev/vdb ]; then
      if ! mount -t ext4 -o noatime /dev/vdb /data 2>/dev/null; then
        if command -v mkfs.ext4 >/dev/null 2>&1; then
          mkfs.ext4 -F -L CEDRYU_DATA /dev/vdb >>"$LOG" 2>&1 || true
          mount -t ext4 -o noatime /dev/vdb /data >>"$LOG" 2>&1 || true
        fi
      fi
    fi
    if grep -q ' /data ' /proc/mounts 2>/dev/null; then
      mkdir -p /data/home/cedryu /data/etc
      chown -R cedryu:cedryu /data/home/cedryu 2>/dev/null || true
      mount --bind /data/home/cedryu /home/cedryu 2>/dev/null || true
    else
      mount -t tmpfs -o size=128M,mode=0755 tmpfs /home 2>/dev/null || true
      mkdir -p /home/cedryu
      chown -R cedryu:cedryu /home/cedryu 2>/dev/null || true
    fi
    ;;
  stop)
    umount /home/cedryu 2>/dev/null || true
    umount /data 2>/dev/null || true
    swapoff /dev/zram0 2>/dev/null || true
    ;;
esac
exit 0
EOF
chmod 0755 "$OVL/etc/init.d/S15cedryu-storage"

# 5. 在 Sway 設定鎖定 Virtual-1 為 1280x800（避免 QEMU 預設窄解析度裁切頂列左側按鈕）
if [ -f "$OVL/etc/sway/config" ] && ! grep -q '^output Virtual-1 resolution' "$OVL/etc/sway/config"; then
  sed -i '/^output \* bg /a output Virtual-1 resolution 1280x800' "$OVL/etc/sway/config"
fi

# 6. 重新打包 rootfs.erofs（不重編 mesa3d / wlroots / sway）
rm -f "$BR/output/build/locales.nopurge"
make

echo "=== 檢查目標系統 locale 與 udev 規則 ==="
ls -la "$BR/output/target/usr/lib/locale/" 2>&1 || echo "MISS: usr/lib/locale"
ls -la "$BR/output/target/etc/udev/rules.d/" 2>&1 || true
ls -lh "$BR/output/images/rootfs.erofs"
fsck.erofs "$BR/output/images/rootfs.erofs" && echo "EROFS FIXED OK"
if [ -f "$BR/output/target/usr/lib/locale/locale-archive" ] || [ -d "$BR/output/target/usr/lib/locale/en_US.utf8" ]; then
  echo "LOCALE EN_US.UTF-8 READY"
else
  echo "WARN: 未偵測到 locale-archive / en_US.utf8，需進一步確認 Buildroot locale 產生步驟"
fi
