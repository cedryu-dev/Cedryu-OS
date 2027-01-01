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
