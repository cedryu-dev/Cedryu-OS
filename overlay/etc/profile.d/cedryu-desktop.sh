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
  echo "Starting Cedryu OS (labwc Obsidian)..."
  if ! /usr/bin/cedryu-session; then
    echo "Wayland session exited. Check /tmp/labwc.log"
  fi
fi
