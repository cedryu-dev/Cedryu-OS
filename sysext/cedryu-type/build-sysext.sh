#!/usr/bin/env bash
set -euo pipefail

# Cedryu OS v0.1.0 (AlmaLinux 11 base) — cedryu-type v0.8.1 systemd-sysext 打包腳本
# 嚴格釘版於 tag v0.8.1，絕不追蹤 main HEAD

REPO_URL="${CEDRYU_TYPE_REPO:-https://github.com/cedryu-dev/cedryu-type.git}"
TAG="v0.8.1"
EXPECTED_SHA="c10a38ae9dd6983930b0e176505f88e4864991a6"

# AlmaLinux 11 (RHEL 系) 預設使用 /usr/lib64
PREFIX="${PREFIX:-/usr}"
LIBDIR="${LIBDIR:-/usr/lib64}"

# 對齊 Cedryu OS /etc/os-release（可透過環境變數覆寫，例如 SYSEXT_ID=_any）
SYSEXT_ID="${SYSEXT_ID:-cedryu}"
SYSEXT_VERSION_ID="${SYSEXT_VERSION_ID:-0.1.0}"
RAW_FORMAT="${RAW_FORMAT:-squashfs}" # squashfs | erofs

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="${WORK_DIR:-$SCRIPT_DIR/.work}"
SRC_DIR="$WORK_DIR/cedryu-type-src"
STAGING="$WORK_DIR/staging"
OUT_DIR="${OUT_DIR:-$SCRIPT_DIR/out}"
OUT_RAW="$OUT_DIR/cedryu-type.raw"

mkdir -p "$WORK_DIR" "$OUT_DIR"
rm -rf "$STAGING"
mkdir -p "$STAGING"

echo "=== 1. 拉取上游 cedryu-type ${TAG} 並驗證 Commit SHA ==="
if [ ! -d "$SRC_DIR/.git" ]; then
  git clone --no-checkout "$REPO_URL" "$SRC_DIR"
fi
git -C "$SRC_DIR" fetch --depth 1 origin "refs/tags/${TAG}:refs/tags/${TAG}" --force
git -C "$SRC_DIR" checkout --detach "refs/tags/${TAG}"

ACTUAL_SHA="$(git -C "$SRC_DIR" rev-parse HEAD)"
if [ "$ACTUAL_SHA" != "$EXPECTED_SHA" ]; then
  echo "ERROR: Commit SHA 不符！預期 ${EXPECTED_SHA}，實際 ${ACTUAL_SHA}" >&2
  exit 1
fi
echo "OK: Verified HEAD == ${ACTUAL_SHA} (${TAG})"

echo "=== 2. 執行暫存安裝 (build_and_install.sh, 絕不呼叫 install.sh) ==="
(
  cd "$SRC_DIR"
  DESTDIR="$STAGING" PREFIX="$PREFIX" LIBDIR="$LIBDIR" ./build_and_install.sh
)

echo "=== 3. 驗證 11 項必備產物與去撞名斷言 ==="
REQUIRED_FILES=(
  "${LIBDIR}/fcitx5/cedryu_type.so"
  "${PREFIX}/share/fcitx5/addon/cedryu_type.conf"
  "${PREFIX}/share/fcitx5/inputmethod/cedryu-type.conf"
  "${PREFIX}/bin/cedryu-type-ctl"
  "${PREFIX}/bin/cedryu-settings"
  "${PREFIX}/share/applications/cedryu-type-settings.desktop"
  "${PREFIX}/share/icons/hicolor/scalable/apps/fcitx-cedryu-type.svg"
  "${PREFIX}/share/icons/hicolor/scalable/apps/org.fcitx.Fcitx5.fcitx-cedryu-type.svg"
  "${PREFIX}/share/licenses/cedryu-type/LICENSE"
  "${PREFIX}/share/licenses/cedryu-type/THIRD_PARTY_NOTICES.md"
  "${PREFIX}/share/licenses/cedryu-type/LGPL-2.1.txt"
)

MISSING=0
for rel in "${REQUIRED_FILES[@]}"; do
  if [ ! -e "${STAGING}${rel}" ]; then
    echo "ERROR: 缺少必備產物: ${STAGING}${rel}" >&2
    MISSING=1
  fi
done
[ "$MISSING" -eq 0 ] || exit 1

if ! grep -q '^Version=0\.8\.1$' "${STAGING}${PREFIX}/share/fcitx5/addon/cedryu_type.conf"; then
  echo "ERROR: addon/cedryu_type.conf 版本號不是 Version=0.8.1" >&2
  exit 1
fi

if [ -e "${STAGING}${PREFIX}/bin/cedryu-ctl" ] || [ -L "${STAGING}${PREFIX}/bin/cedryu-ctl" ]; then
  echo "ERROR: 偵測到禁止檔案 ${STAGING}${PREFIX}/bin/cedryu-ctl（會覆蓋系統控制平面）" >&2
  exit 1
fi
echo "OK: 11 項產物全數存在、Version=0.8.1 吻合，且未產生 /usr/bin/cedryu-ctl"

echo "=== 4. 寫入 extension-release.cedryu-type ==="
EXT_REL_DIR="${STAGING}/usr/lib/extension-release.d"
mkdir -p "$EXT_REL_DIR"
{
  echo "ID=${SYSEXT_ID}"
  if [ "$SYSEXT_ID" != "_any" ] && [ -n "$SYSEXT_VERSION_ID" ]; then
    echo "VERSION_ID=${SYSEXT_VERSION_ID}"
  fi
  echo "ARCHITECTURE=$(uname -m | sed -e "s/^x86_64$/x86-64/" -e "s/^aarch64$/arm64/")"
} > "${EXT_REL_DIR}/extension-release.cedryu-type"
cat "${EXT_REL_DIR}/extension-release.cedryu-type"

echo "=== 5. 封裝 systemd-sysext 映像 (${RAW_FORMAT}) ==="
rm -f "$OUT_RAW" "${OUT_RAW}.sha256"
case "$RAW_FORMAT" in
  squashfs)
    command -v mksquashfs >/dev/null 2>&1 || { echo "ERROR: 找不到 mksquashfs (請安裝 squashfs-tools)" >&2; exit 1; }
    mksquashfs "$STAGING" "$OUT_RAW" -noappend -comp zstd -all-root
    ;;
  erofs)
    command -v mkfs.erofs >/dev/null 2>&1 || { echo "ERROR: 找不到 mkfs.erofs (請安裝 erofs-utils)" >&2; exit 1; }
    EROFS_OPTS=(-zlz4hc,12 --force-uid=0 --force-gid=0)
    SELINUX_FC="${SELINUX_FILE_CONTEXTS:-/etc/selinux/targeted/contexts/files/file_contexts}"
    if [ -f "$SELINUX_FC" ]; then
      EROFS_OPTS+=(--file-contexts="$SELINUX_FC" --mount-point=/)
    fi
    mkfs.erofs "${EROFS_OPTS[@]}" "$OUT_RAW" "$STAGING"
    ;;
  *)
    echo "ERROR: 不支援的 RAW_FORMAT=${RAW_FORMAT}（請使用 squashfs 或 erofs）" >&2
    exit 1
    ;;
esac

sha256sum "$OUT_RAW" > "${OUT_RAW}.sha256"
ls -lh "$OUT_RAW" "${OUT_RAW}.sha256"
cat "${OUT_RAW}.sha256"
echo "SYSEXT BUILD OK: ${OUT_RAW}"
