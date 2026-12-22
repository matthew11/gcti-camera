#!/bin/sh
# Remove the gcti-camera DKMS package / modules and modprobe softdeps.
set -eu

KVER=$(uname -r)
PKG_NAME="gcti-camera"
CONF_DST="/etc/modprobe.d/gcti-camera.conf"
MODDIR="/lib/modules/$KVER"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root (e.g. sudo sh $0)" >&2
    exit 1
fi

if command -v dkms >/dev/null 2>&1; then
    dkms status 2>/dev/null |
        awk -v pkg="$PKG_NAME" '
            {
                line = $0
                sub(/^[ \t]+/, "", line)
                if (index(line, pkg "/") == 1) {
                    v = substr(line, length(pkg) + 2)
                    sub(/[:,].*$/, "", v)
                    sub(/[ \t]+$/, "", v)
                    if (v != "")
                        print v
                }
            }
        ' | sort -u |
        while IFS= read -r oldver; do
            [ -n "$oldver" ] || continue
            echo "Removing DKMS module ${PKG_NAME}/${oldver}"
            dkms remove -m "$PKG_NAME" -v "$oldver" --all || true
        done
fi

rm -rf "/var/lib/dkms/$PKG_NAME"
rm -f "$CONF_DST"
rm -rf "$MODDIR/updates/gcti-camera"
rm -rf /usr/src/"${PKG_NAME}"-*

depmod -a "$KVER"
echo "Removed ${PKG_NAME}. Reboot to unload gcti_bridge and release the fwnode graph."
