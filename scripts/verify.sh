#!/bin/sh
# Read-only verification for the gcti-camera stack.
# Usage: sh scripts/verify.sh [--capture]
set -u

DO_CAPTURE=0
if [ "${1:-}" = "--capture" ]; then
    DO_CAPTURE=1
elif [ -n "${1:-}" ]; then
    echo "Usage: sh $0 [--capture]" >&2
    exit 2
fi

KVER=$(uname -r)
FAIL=0

echo "== Kernel: $KVER =="

echo
echo "== Required kernel IPU6 modules (base kernel package) =="
for m in intel_ipu6 intel_ipu6_isys ipu_bridge; do
    p=$(modinfo -n "$m" 2>/dev/null || true)
    if [ -n "$p" ]; then
        printf '  OK   %-16s %s\n' "$m" "$p"
    else
        printf '  FAIL %-16s not found\n' "$m"
        FAIL=1
    fi
done

echo
echo "== gcti-camera modules =="
for m in gcti_bridge gc5035; do
    p=$(modinfo -n "$m" 2>/dev/null || true)
    case "$p" in
        */updates/*) printf '  OK   %-16s %s\n' "$m" "$p" ;;
        '')          printf '  FAIL %-16s not found\n' "$m"; FAIL=1 ;;
        *)           printf '  WARN %-16s %s (expected under updates/)\n' "$m" "$p" ;;
    esac
done

if command -v dkms >/dev/null 2>&1; then
    echo
    echo "== DKMS =="
    dkms status 2>/dev/null | grep -E '^gcti-camera/' || echo "  WARN gcti-camera not listed by dkms"
fi

echo
echo "== Loaded modules =="
for m in gcti_bridge gc5035 ipu_bridge intel_ipu6 intel_ipu6_isys; do
    if lsmod | awk '{print $1}' | grep -qx "$m"; then
        printf '  OK   %s loaded\n' "$m"
    else
        printf '  FAIL %s not loaded\n' "$m"
        FAIL=1
    fi
done

echo
echo "== Sensor subdevice =="
FOUND=0
for f in /sys/class/video4linux/*/name; do
    [ -r "$f" ] || continue
    if grep -q 'gc5035' "$f"; then
        echo "  OK   $(basename "$(dirname "$f")"): $(cat "$f")"
        FOUND=1
    fi
done
if [ "$FOUND" -eq 0 ]; then
    echo "  FAIL no gc5035 subdevice found under /sys/class/video4linux"
    FAIL=1
fi

echo
echo "== Recent kernel log =="
if journalctl -k -b --no-pager >/dev/null 2>&1; then
    journalctl -k -b --no-pager 2>/dev/null |
        grep -E 'gcti_bridge|gc5035|intel-ipu6|intel_ipu6' | tail -12 |
        sed 's/^/  /'
else
    echo "  (journalctl -k not available)"
fi

if command -v wpctl >/dev/null 2>&1; then
    echo
    echo "== PipeWire / WirePlumber =="
    if wpctl status 2>/dev/null | grep -q 'gc5035'; then
        echo "  OK   gc5035 visible in wpctl status"
    else
        echo "  WARN gc5035 not visible in wpctl status (session/WirePlumber?)"
    fi
fi

if [ "$DO_CAPTURE" -eq 1 ]; then
    echo
    echo "== libcamerasrc capture test =="
    if command -v gst-launch-1.0 >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1; then
        if timeout 8 gst-launch-1.0 -q libcamerasrc ! videoconvert ! fakesink num-buffers=5 >/dev/null 2>&1; then
            echo "  OK   5 frames captured through libcamerasrc"
        else
            echo "  FAIL libcamerasrc capture failed"
            FAIL=1
        fi
    else
        echo "  WARN gst-launch-1.0 or timeout not installed; skipping capture"
    fi
fi

echo
if [ "$FAIL" -eq 0 ]; then
    echo "Result: OK"
else
    echo "Result: FAILED"
fi
exit "$FAIL"
