#!/bin/sh
# Read-only verification for the gcti-camera stack (GC5035 + GC8034).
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
PKG_MODULES="gcti_bridge gc5035 gc8034"
SENSORS="gc5035 gc8034"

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
for m in $PKG_MODULES; do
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
for m in gcti_bridge gc5035 gc8034 ipu_bridge intel_ipu6 intel_ipu6_isys; do
    if lsmod | awk '{print $1}' | grep -qx "$m"; then
        printf '  OK   %s loaded\n' "$m"
    else
        printf '  FAIL %s not loaded\n' "$m"
        FAIL=1
    fi
done

echo
echo "== Sensor subdevices =="
for sensor in $SENSORS; do
    FOUND=0
    for f in /sys/class/video4linux/*/name; do
        [ -r "$f" ] || continue
        if grep -q "$sensor" "$f"; then
            echo "  OK   $sensor -> $(basename "$(dirname "$f")"): $(cat "$f")"
            FOUND=1
        fi
    done
    if [ "$FOUND" -eq 0 ]; then
        echo "  FAIL no $sensor subdevice found under /sys/class/video4linux"
        FAIL=1
    fi
done

echo
echo "== Recent kernel log =="
if journalctl -k -b --no-pager >/dev/null 2>&1; then
    journalctl -k -b --no-pager 2>/dev/null |
        grep -E 'gcti_bridge|gc5035|gc8034|intel-ipu6|intel_ipu6' | tail -16 |
        sed 's/^/  /'
else
    echo "  (journalctl -k not available)"
fi

if command -v wpctl >/dev/null 2>&1; then
    echo
    echo "== PipeWire / WirePlumber =="
    for sensor in $SENSORS; do
        if wpctl status 2>/dev/null | grep -q "$sensor"; then
            echo "  OK   $sensor visible in wpctl status"
        else
            echo "  WARN $sensor not visible in wpctl status (session/WirePlumber?)"
        fi
    done
fi

if [ "$DO_CAPTURE" -eq 1 ]; then
    echo
    echo "== libcamerasrc capture test =="
    if command -v gst-launch-1.0 >/dev/null 2>&1 && command -v timeout >/dev/null 2>&1; then
        if command -v cam >/dev/null 2>&1; then
            for sensor in $SENSORS; do
                case "$sensor" in
                    gc5035) hid=GCTI5035 ;;
                    gc8034) hid=GCTI8034 ;;
                    *) echo "  FAIL unknown sensor $sensor"; FAIL=1; continue ;;
                esac
                fwnode_path=$(cat "/sys/bus/i2c/devices/i2c-$hid:00/firmware_node/path" 2>/dev/null)
                if [ -z "$fwnode_path" ]; then
                    echo "  FAIL no ACPI path found for $sensor ($hid)"
                    FAIL=1
                    continue
                fi
                camera_line=$(cam -l 2>/dev/null | grep -F "($fwnode_path)" | head -n 1)
                camera_id=$(printf '%s' "$camera_line" |
                    sed -n 's/.*(\(.*\))/\1/p')
                if [ -z "$camera_id" ]; then
                    echo "  FAIL no libcamera camera ID found for $sensor ($fwnode_path)"
                    FAIL=1
                    continue
                fi
                # GStreamer's pipeline parser consumes one backslash level.
                camera_arg=$(printf '%s' "$camera_id" | sed 's/\\/\\\\/g')
                if timeout 8 gst-launch-1.0 -q libcamerasrc \
                    "camera-name=$camera_arg" ! videoconvert ! fakesink \
                    num-buffers=5 >/dev/null 2>&1; then
                    echo "  OK   5 frames captured from $sensor through libcamerasrc"
                else
                    echo "  FAIL libcamerasrc capture failed for $sensor"
                    FAIL=1
                fi
            done
        else
            echo "  WARN cam (libcamera-tools) not installed; skipping per-camera capture"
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
