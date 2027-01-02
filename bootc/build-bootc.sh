#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IMAGE_TAG="${IMAGE_TAG:-localhost/cedryu-os:0.1.0}"
BASE_IMAGE="${BASE_IMAGE:-quay.io/fedora/fedora-bootc:latest}"
SYSEXT_RAW_FORMAT="${SYSEXT_RAW_FORMAT:-erofs}"

echo "=== 建置 Cedryu OS bootc 映像 ==="
echo "BASE_IMAGE=${BASE_IMAGE}"
echo "IMAGE_TAG=${IMAGE_TAG}"
echo "SYSEXT_RAW_FORMAT=${SYSEXT_RAW_FORMAT}"

podman build \
  --build-arg "BASE_IMAGE=${BASE_IMAGE}" \
  --build-arg "SYSEXT_RAW_FORMAT=${SYSEXT_RAW_FORMAT}" \
  -f "$ROOT/bootc/Containerfile" \
  -t "$IMAGE_TAG" \
  "$ROOT"

echo "=== 驗證映像內關鍵產物（不啟動 VM 的快速靜態檢查）==="
podman run --rm "$IMAGE_TAG" sh -c '
  set -e
  test -x /usr/bin/cedryu-ctl
  test -L /usr/bin/cedryu
  test -f /etc/cedryu/cedryu.toml
  test -f /usr/lib/extensions/cedryu-type.raw
  grep -q "^VARIANT_ID=cedryu$" /etc/os-release
  grep -q "^ID=fedora$" /etc/os-release
  systemctl is-enabled systemd-sysext.service
  /usr/bin/cedryu-ctl --help | head -n 3
'
echo "BOOTC IMAGE BUILD & STATIC CHECK OK: ${IMAGE_TAG}"
