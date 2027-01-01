#!/usr/bin/env bash
set -euo pipefail
IND="$HOME/dev/cedryu-independent"
KERNEL="$HOME/dev/cedryu-os/work/boot-x86_64/vmlinuz"
KCFG="$HOME/dev/cedryu-kernel/linux-6.18.71/.config"
ROOTFS="$IND/buildroot/output/images/rootfs.erofs"
DATA_DISK="$IND/data.qcow2"

if [ ! -f "$DATA_DISK" ]; then
  echo "建立 4G 持久化資料碟 $DATA_DISK ..."
  qemu-img create -f qcow2 "$DATA_DISK" 4G
fi

INPUT_ARGS=()
if grep -qE '^CONFIG_VIRTIO_INPUT=(y|m)' "$KCFG" 2>/dev/null; then
  INPUT_ARGS=(-device virtio-keyboard-pci -device virtio-tablet-pci)
elif grep -qE '^CONFIG_USB_HID=(y|m)' "$KCFG" 2>/dev/null; then
  INPUT_ARGS=(-usb -device usb-tablet)
fi

exec qemu-system-x86_64 \
  -enable-kvm -cpu host -m 2048 -smp 4 \
  -kernel "$KERNEL" \
  -drive file="$ROOTFS",format=raw,if=virtio,readonly=on \
  -drive file="$DATA_DISK",format=qcow2,if=virtio \
  -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2222-:22 \
  -vga none -device virtio-vga,xres=1280,yres=800 \
  "${INPUT_ARGS[@]}" \
  -serial stdio \
  -append "root=/dev/vda rootfstype=erofs ro console=tty0 console=ttyS0,115200 net.ifnames=0"
