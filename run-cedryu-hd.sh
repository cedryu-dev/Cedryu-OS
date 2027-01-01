#!/usr/bin/env bash
set -euo pipefail
IND="$HOME/dev/cedryu-independent"
KERNEL="$HOME/dev/cedryu-os/work/boot-x86_64/vmlinuz"
KCFG="$HOME/dev/cedryu-kernel/linux-6.18.71/.config"
ROOTFS="$IND/buildroot/output/images/rootfs.erofs"
DATA_DISK="$IND/data.qcow2"

[ -f "$DATA_DISK" ] || qemu-img create -f qcow2 "$DATA_DISK" 4G

INPUT_ARGS=()
if grep -qE '^CONFIG_VIRTIO_INPUT=(y|m)' "$KCFG" 2>/dev/null; then
  INPUT_ARGS=(-device virtio-keyboard-pci -device virtio-tablet-pci)
elif grep -qE '^CONFIG_USB_HID=(y|m)' "$KCFG" 2>/dev/null; then
  INPUT_ARGS=(-usb -device usb-tablet)
fi

DISP_HELP="$(qemu-system-x86_64 -display help 2>/dev/null || true)"
DEV_HELP="$(qemu-system-x86_64 -device help 2>/dev/null || true)"

GPU_ARGS=(-vga none -device virtio-vga,xres=1600,yres=900)
DISP_ARGS=(-display gtk,zoom-to-fit=off)

if [ "${CEDRYU_GL:-1}" = "1" ] && printf '%s\n' "$DEV_HELP" | grep -q '"virtio-vga-gl"'; then
  GPU_ARGS=(-vga none -device virtio-vga-gl,xres=1600,yres=900)
  if [ "${CEDRYU_UI:-auto}" = "sdl" ] || { [ "${CEDRYU_UI:-auto}" = "auto" ] && printf '%s\n' "$DISP_HELP" | grep -qx 'sdl'; }; then
    DISP_ARGS=(-display sdl,gl=on)
    echo "啟用 VirGL 3D GPU 加速 (SDL + OpenGL)"
  else
    export GDK_DEBUG="${GDK_DEBUG:-gl-egl}"
    DISP_ARGS=(-display gtk,gl=on,zoom-to-fit=off)
    echo "啟用 VirGL 3D GPU 加速 (GTK + GDK_DEBUG=gl-egl)"
  fi
else
  echo "使用 2D 點對點清晰模式 (注意：niri 需要 VirGL 3D 才能執行)"
fi

exec qemu-system-x86_64 \
  -enable-kvm -cpu host -m 2048 -smp 4 \
  -kernel "$KERNEL" \
  -drive file="$ROOTFS",format=raw,if=virtio,readonly=on \
  -drive file="$DATA_DISK",format=qcow2,if=virtio \
  -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2222-:22 \
  "${GPU_ARGS[@]}" \
  "${DISP_ARGS[@]}" \
  "${INPUT_ARGS[@]}" \
  -serial stdio \
  -append "root=/dev/vda rootfstype=erofs ro console=tty0 console=ttyS0,115200 net.ifnames=0"
