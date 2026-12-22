#!/bin/sh
# Distro-independent installer for the GC5035 / GCTI sensor bridge package.
# Usage: sudo sh scripts/install.sh
set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_DIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
KVER=$(uname -r)
KDIR="/lib/modules/$KVER/build"
MODDIR="/lib/modules/$KVER"
PKG_NAME="gcti-camera"
PKG_VERSION="1.1"
SRC_DIR="/usr/src/${PKG_NAME}-${PKG_VERSION}"
CONF_DST="/etc/modprobe.d/gcti-camera.conf"

if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: run as root (e.g. sudo sh $0)" >&2
    exit 1
fi

if [ ! -e "$KDIR" ]; then
    echo "ERROR: kernel headers/build tree not found: $KDIR" >&2
    exit 1
fi

echo "== Installing ${PKG_NAME} ${PKG_VERSION} for kernel ${KVER} =="

find_sign_file() {
    for c in "$KDIR/scripts/sign-file" \
             /usr/lib/linux-kbuild-*/scripts/sign-file \
             /usr/src/linux-headers-$KVER/scripts/sign-file; do
        [ -x "$c" ] && { printf '%s\n' "$c"; return 0; }
    done
    return 1
}

find_mok_pair() {
    for k in /var/lib/shim-signed/mok/MOK.priv /var/lib/dkms/mok.key; do
        case "$k" in
            *shim-signed*) c=/var/lib/shim-signed/mok/MOK.der ;;
            *)             c=/var/lib/dkms/mok.pub ;;
        esac
        if [ -f "$k" ] && [ -f "$c" ]; then
            printf '%s %s\n' "$k" "$c"
            return 0
        fi
    done
    if [ -n "${MOK_PRIV:-}" ] && [ -n "${MOK_CERT:-}" ] &&
       [ -f "$MOK_PRIV" ] && [ -f "$MOK_CERT" ]; then
        printf '%s %s\n' "$MOK_PRIV" "$MOK_CERT"
        return 0
    fi
    return 1
}

sign_module_file() {
    modfile=$1
    if ! sf=$(find_sign_file); then
        echo "WARNING: sign-file not found; leaving $modfile unsigned" >&2
        return 0
    fi
    if ! pair=$(find_mok_pair); then
        echo "WARNING: no MOK signing key found; leaving $modfile unsigned" >&2
        return 0
    fi
    set -- $pair
    "$sf" sha512 "$1" "$2" "$modfile"
}

remove_existing_dkms() {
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
                echo "Removing existing DKMS module ${PKG_NAME}/${oldver}"
                dkms remove -m "$PKG_NAME" -v "$oldver" --all || true
            done
    fi
    rm -rf "/var/lib/dkms/$PKG_NAME"
    rm -rf /usr/src/"${PKG_NAME}"-*
}

install_direct() {
    echo "DKMS not found; doing a direct build/install."
    remove_existing_dkms
    STAGE=$(mktemp -d)
    trap 'rm -rf "$STAGE"' EXIT

    make -C "$REPO_DIR" KDIR="$KDIR" modules
    cp "$REPO_DIR/gc5035.ko" "$REPO_DIR/gc8034.ko" \
       "$REPO_DIR/gcti_bridge.ko" "$STAGE/"
    sign_module_file "$STAGE/gc5035.ko"
    sign_module_file "$STAGE/gc8034.ko"
    sign_module_file "$STAGE/gcti_bridge.ko"

    rm -rf "$MODDIR/updates/gcti-camera"
    install -d "$MODDIR/updates/gcti-camera"
    install -m 0644 "$STAGE/gc5035.ko" \
        "$MODDIR/updates/gcti-camera/gc5035.ko"
    install -m 0644 "$STAGE/gc8034.ko" \
        "$MODDIR/updates/gcti-camera/gc8034.ko"
    install -m 0644 "$STAGE/gcti_bridge.ko" \
        "$MODDIR/updates/gcti-camera/gcti_bridge.ko"
}

install_dkms() {
    echo "Installing via DKMS."
    remove_existing_dkms
    rm -rf "$SRC_DIR"
    mkdir -p "$SRC_DIR/src"
    cp "$REPO_DIR/Makefile" "$REPO_DIR/dkms.conf" "$SRC_DIR/"
    cp "$REPO_DIR"/src/*.c "$SRC_DIR/src/"
    cp -a "$REPO_DIR/modprobe.d" "$SRC_DIR/"
    cp -a "$REPO_DIR/scripts" "$SRC_DIR/"
    for f in README.md LICENSE; do
        [ -f "$REPO_DIR/$f" ] && cp "$REPO_DIR/$f" "$SRC_DIR/"
    done

    if dkms status -m "$PKG_NAME" -v "$PKG_VERSION" 2>/dev/null | grep -q .; then
        dkms remove -m "$PKG_NAME" -v "$PKG_VERSION" --all || true
    fi
    dkms add -m "$PKG_NAME" -v "$PKG_VERSION"
    dkms build -m "$PKG_NAME" -v "$PKG_VERSION" -k "$KVER"
    dkms install -m "$PKG_NAME" -v "$PKG_VERSION" -k "$KVER" --force
}

if command -v dkms >/dev/null 2>&1; then
    install_dkms
else
    install_direct
fi

echo "Installing modprobe softdeps: $CONF_DST"
install -D -m 0644 "$REPO_DIR/modprobe.d/gcti-camera.conf" "$CONF_DST"

echo "Running depmod -a $KVER"
depmod -a "$KVER"

echo "Resolved module paths:"
echo "  gc5035:      $(modinfo -n gc5035 2>/dev/null || echo '<not found>')"
echo "  gc8034:      $(modinfo -n gc8034 2>/dev/null || echo '<not found>')"
echo "  gcti_bridge: $(modinfo -n gcti_bridge 2>/dev/null || echo '<not found>')"
echo "  ipu_bridge:  $(modinfo -n ipu_bridge 2>/dev/null || echo '<not found>')"

if [ -f /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c ]; then
    echo "Secure Boot is enabled; installed modules should be MOK-signed."
    modinfo gcti_bridge 2>/dev/null | grep -E '^(signer|sig_key):' || true
fi

if id -u "${SUDO_USER:-}" >/dev/null 2>&1; then
    if ! id -nG "$SUDO_USER" | tr ' ' '\n' | grep -qx video; then
        echo "NOTE: user '$SUDO_USER' is not in the 'video' group."
        echo "      For PipeWire/WirePlumber camera access run: sudo usermod -aG video $SUDO_USER"
        echo "      and log out/in (or reboot)."
    fi
fi

echo
echo "Installation done. A REBOOT is required so gcti_bridge loads before intel_ipu6/gc5035/gc8034."
echo "After reboot verify with:"
echo "  sh $REPO_DIR/scripts/verify.sh --capture"
echo "or manually:"
echo "  lsmod | grep -E 'gcti_bridge|gc5035|gc8034|ipu_bridge'"
echo "  journalctl -k -b | grep -E 'gcti_bridge|gc5035|gc8034'"
echo "  wpctl status   # should show gc5035 and gc8034 [libcamera]"
