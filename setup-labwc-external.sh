#!/usr/bin/env bash
set -euo pipefail
unset LD_LIBRARY_PATH

IND="$HOME/dev/cedryu-independent"
BR="$IND/buildroot"
EXT="$IND/br2-external"
LABWC_VER="0.20.2"

mkdir -p "$EXT/package/labwc" "$BR/dl/labwc"

cat > "$EXT/external.desc" <<'EOF'
name: CEDRYU
desc: Cedryu OS External Packages (labwc)
EOF

cat > "$EXT/external.mk" <<'EOF'
include $(sort $(wildcard $(BR2_EXTERNAL_CEDRYU_PATH)/package/*/*.mk))
EOF

cat > "$EXT/Config.in" <<'EOF'
source "$BR2_EXTERNAL_CEDRYU_PATH/package/labwc/Config.in"
EOF

cat > "$EXT/package/labwc/Config.in" <<'EOF'
config BR2_PACKAGE_LABWC
	bool "labwc"
	depends on !BR2_STATIC_LIBS
	depends on BR2_PACKAGE_HAS_UDEV
	depends on BR2_PACKAGE_HAS_LIBEGL
	depends on BR2_PACKAGE_HAS_LIBGLES
	depends on BR2_PACKAGE_HAS_LIBGBM
	select BR2_PACKAGE_WLROOTS
	select BR2_PACKAGE_WAYLAND
	select BR2_PACKAGE_WAYLAND_PROTOCOLS
	select BR2_PACKAGE_LIBINPUT
	select BR2_PACKAGE_LIBXKBCOMMON
	select BR2_PACKAGE_LIBXML2
	select BR2_PACKAGE_LIBGLIB2
	select BR2_PACKAGE_CAIRO
	select BR2_PACKAGE_CAIRO_PNG
	select BR2_PACKAGE_PANGO
	select BR2_PACKAGE_LIBPNG
	select BR2_PACKAGE_XKEYBOARD_CONFIG
	help
	  Window-stacking Wayland compositor inspired by Openbox.

	  https://github.com/labwc/labwc
EOF

cat > "$EXT/package/labwc/labwc.mk" <<'EOF'
################################################################################
#
# labwc
#
################################################################################

LABWC_VERSION = 0.20.2
LABWC_SITE = $(call github,labwc,labwc,$(LABWC_VERSION))
LABWC_LICENSE = GPL-2.0-only
LABWC_LICENSE_FILES = LICENSE
LABWC_DEPENDENCIES = \
	host-pkgconf \
	wlroots \
	wayland \
	wayland-protocols \
	libinput \
	libxkbcommon \
	libxml2 \
	libglib2 \
	cairo \
	pango \
	libpng

LABWC_CONF_OPTS = \
	-Dxwayland=disabled \
	-Dman-pages=disabled \
	-Dnls=disabled \
	-Dsvg=disabled \
	-Dicon=disabled

$(eval $(meson-package))
EOF

TARBALL="$BR/dl/labwc/labwc-${LABWC_VER}.tar.gz"
if [ ! -s "$TARBALL" ]; then
  curl -fL "https://github.com/labwc/labwc/archive/refs/tags/${LABWC_VER}.tar.gz" -o "$TARBALL"
fi
TAR_SHA="$(sha256sum "$TARBALL" | awk '{print $1}')"
LIC_SHA="$(tar -xOf "$TARBALL" "labwc-${LABWC_VER}/LICENSE" | sha256sum | awk '{print $1}')"
cat > "$EXT/package/labwc/labwc.hash" <<EOF
sha256  ${TAR_SHA}  labwc-${LABWC_VER}.tar.gz
sha256  ${LIC_SHA}  LICENSE
EOF

cd "$BR"
grep -vE '^(# )?(BR2_PACKAGE_LABWC|BR2_PACKAGE_LIBXML2|BR2_GENERATE_LOCALE|BR2_ENABLE_LOCALE_PURGE|BR2_ENABLE_LOCALE_WHITELIST)( |=)' .config > .config.tmp
cat >> .config.tmp <<'EOF'
BR2_PACKAGE_LIBXML2=y
BR2_PACKAGE_LABWC=y
BR2_GENERATE_LOCALE="en_US.UTF-8"
# BR2_ENABLE_LOCALE_PURGE is not set
EOF
mv .config.tmp .config

make BR2_EXTERNAL="$EXT" olddefconfig
grep -E '^(BR2_PACKAGE_LABWC|BR2_PACKAGE_LIBXML2|BR2_PACKAGE_WLROOTS|BR2_GENERATE_LOCALE)=' .config

make BR2_EXTERNAL="$EXT" labwc
ls -lh "$BR/output/target/usr/bin/labwc"
echo "LABWC 0.20.2 BUILT OK"
