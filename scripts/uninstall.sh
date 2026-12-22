#!/bin/sh
# Remove the gcti-camera DKMS package / modules and modprobe softdeps.
set -eu

KVER=$(uname -r)
PKG_NAME="gcti-camera"
PKG_VERSION="1.0"
SRC_DIR="/usr/src/${PKG_NAME}-${PKG_VERSION}"
CONF_DST="/etc/modprobe.d/gcti-camera.conf"
MODDIR="/lib/modules/$KVER"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root (e.g. sudo sh $0)" >&2
    exit 1
fi

if command -v dkms >/dev/null 2>&1; then
    if dkms status -m "$PKG_NAME" -v "$PKG_VERSION" 2>/dev/null | grep -q .; then
        dkms remove -m "$PKG_NAME" -v "$PKG_VERSION" --all || true
    fi
fi

rm -f "$CONF_DST"
rm -rf "$MODDIR/updates/gcti-camera"
rm -rf "$SRC_DIR"

depmod -a "$KVER"
echo "Removed ${PKG_NAME}. Reboot to unload gcti_bridge and release the fwnode graph."
