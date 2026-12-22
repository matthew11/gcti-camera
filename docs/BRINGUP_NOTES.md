# Camera bring-up notes — CHUWI Hi10 Max (Intel IPU6 + GC5035 + GC8034)

> [!NOTE]
> This document and the accompanying code were produced with the assistance
> of an LLM-based coding agent (OpenCode / DeepSeek V4.1 Flash), under human
> direction and hardware validation.

This document records the full investigation, root causes, changes, verification
and current state of getting the GC5035 and GC8034 cameras working on this
tablet under Linux. It is the design and bring-up reference for the portable,
distro-independent `gcti-camera` package.

---

## 1. Hardware and software environment

| Item | Value |
|---|---|
| Device | CHUWI Hi10 Max |
| DMI vendor | `CHUWI Innovation And Technology(ShenZhen)co.,Ltd` |
| DMI product | `Hi10 Max` (V1) |
| DMI board | `CW129-6 N150` (V2) |
| CPU | Intel N150 (Alder Lake-N) |
| IPU | Intel IPU6-v3, PCI `8086:462e` (subsystem `8086:7270`), driver `intel-ipu6` |
| Kernel | Ubuntu 26.04, `7.0.0-48-generic` |
| Secure Boot | Enabled, with enrolled local MOK key `CN=ubuntu Secure Boot Module Signature key` |
| Userspace | libcamera 0.7.0, PipeWire 1.6.2, WirePlumber 0.5.13, GNOME Snapshot 50.0, GStreamer 1.28.2 |

### Cameras / ACPI devices

| ACPI HID | Path | I2C bus / address | Sensor | Status |
|---|---|---|---|---|
| `GCTI5035:00` | `\_SB.PC00.LNK1` | i2c-4 (`i2c_designware.4`), `4-003f` | GalaxyCore GC5035, module ID `CJAK519` | Active (`_STA = 0x0f`), driver works |
| `GCTI8034:00` | `\_SB.PC00.LNK0` | i2c-1 (`i2c_designware.1`), `1-0037` | GalaxyCore GC8034, module ID `gc8034` | Active (`_STA = 0x0f`), driver `gc8034` added in 1.1 |
| `OVTI01AS:00` | `\_SB.PC00.LNK2` | - | OV01A1S (alternate SKU) | Disabled (`_STA = 0`) |
| `INT3474:00` | `\_SB.PC00.I2C4.CAM1` | - | OV2740 (alternate SKU) | Disabled (`_STA = 0`) |
| `INT3472:01` | `\_SB.PC00.DSC0` | - | Power/clock control logic for GCTI8034 | Active |
| `INT3472:02` | `\_SB.PC00.DSC1` | - | Power/clock control logic for GCTI5035 | Active |
| `INT3472:00` | `\_SB.PC00.I2C2.PMIC` | - | Alternate PMIC path | Disabled |
| `INT3472:03..0c` | DSC2..5 / CLP0..5 | - | Unused alternate control blocks | Disabled |

### Exact ACPI dependency / resource mapping

`_DEP` of each sensor resolves to one active `INT3472`:

- **`GCTI5035:00`** (`\_SB.PC00.LNK1`):
  - `_DEP[0]` = `INT3472:02` (`\_SB.PC00.DSC1`)
  - `_DEP[1]` = `device:6c` (the I2C controller device)
  - Module ID from `_DSM` (GUID `822ace8f-2814-4174-a56b-5f029fe079ee`): `CJAK519`
  - `CLDB` fields: `control_logic_type=1`, `control_logic_id=1`,
    `sensor_card_sku=32`, `clock_source=1`
- **`GCTI8034:00`** (`\_SB.PC00.LNK0`):
  - `_DEP[0]` = `INT3472:01` (`\_SB.PC00.DSC0`)
  - `_DEP[1]` = `device:68`
  - Module ID: `gc8034`
  - `CLDB`: `control_logic_type=1`, `control_logic_id=0`,
    `sensor_card_sku=32`, `clock_source=0`

`INT3472` driver (`intel_skl_int3472_discrete`, in-tree) interprets each
INT3472 `_CRS` + `_DSM` (GUID `79234640-9e10-4fea-a5c1-b5aa8b19756f`) into
resources. For these two devices it registers:

- **`INT3472:02-avdd` regulator** for GCTI5035:
  - power-enable GPIO: **GPIO 335** (`_SB.GPI0`, active-high)
  - reset GPIO lookup for sensor: **GPIO 75** (active-low)
  - clock regulator: `INT3472:02-clk`, **19,200,000 Hz**
- **`INT3472:01-avdd` regulator** for GCTI8034:
  - power-enable GPIO: **GPIO 78** (active-high)
  - reset GPIO lookup: **GPIO 79** (active-low)
  - clock: `INT3472:01-clk`, **19,200,000 Hz**

Notes:

- The `_DSM` GPIO encoding has a harmless firmware warning for GCTI5035:
  `avdd ... pin number mismatch _DSM 207 resource 335`. The actual `_CRS`
  resource pin (335) is what the kernel maps and uses.
- Clock control uses the ACPI `_DSM` GUID `82c0d13a-78c5-4244-9bb1-eb8b539a8d11`
  (`ICLK.CLKC(index, enable)` / `ICLK.CLKF(index, bit)`), with the clock index
  from `CLDB.clock_source` (1 for GC5035, 0 for GC8034).
- The INT3472 clock providers are created by `int3472` and mapped via clkdev to
  the sensor device names (`i2c-GCTI5035:00`, etc.).
- The regulators are named `INT3472:xx-avdd` and their consumer supply map is
  attached to the corresponding sensor device (`i2c-GCTI5035:00`).

---

## 2. Initial symptoms

On the unmodified system the OOT `gc5035` driver loaded (via DKMS from
`/usr/src/ipu6-drivers-0.0.0`, module installed as
`/lib/modules/7.0.0-48-generic/ubuntu/dkms/ipu6/gc5035.ko.zst`) and failed:

```
gc5035: loading out-of-tree module taints kernel.
gc5035 i2c-GCTI5035:00: mclk rate set to 0 instead of requested 192000000
gc5035 i2c-GCTI5035:00: supply iovdd not found, using dummy regulator
gc5035 i2c-GCTI5035:00: supply dvdd12 not found, using dummy regulator
gc5035 i2c-GCTI5035:00: supply avdd21 not found, using dummy regulator
gc5035 i2c-GCTI5035:00: error -EREMOTEIO: Sensor ID check failed
gc5035 i2c-GCTI5035:00: probe with driver gc5035 failed with error -121
```

`intel-ipu6` / `intel-ipu6-isys` loaded and created `/dev/video0..31` and
`/dev/media0`, but no sensor was connected to the IPU6 graph. `ipu_bridge`
did not know `GCTI5035` and did not create a sensor software node/endpoint.

---

## 3. Root causes

### 3.1 The OOT `gc5035` driver was written for an older Intel ADL-M patch

The driver contained a custom power/clock path intended for Intel's patched
`int3472`:

- it parsed `_DEP` of the sensor to find `INT3472`,
- read `INT3472`'s `CLDB` ACPI buffer,
- requested GPIOs named `reset`, `pwren`, `pled`,
- called `acpi_evaluate_dsm()` directly with the clock-control GUID to
  enable/disable the sensor clock.

This does not match the mainline `int3472` model on this tablet, which exposes
a normal `avdd` regulator, a clk provider, and a `reset` GPIO lookup.

### 3.2 `acpi_evaluate_reference()` return value was checked incorrectly

In `gc5035_init_power_ctrl()` the driver did:

```c
acpi_status status;
status = acpi_evaluate_reference(handle, "_DEP", NULL, &dep_devices);
if (ACPI_FAILURE(status)) { ... return; }
```

`acpi_evaluate_reference()` returns `bool` (`true` = success), not
`acpi_status`. Assigning `true` (1) to `acpi_status` makes `ACPI_FAILURE(1)`
evaluate to true, so the driver **always treated `_DEP` evaluation as failed**
and returned before touching any power/clock/GPIO resource. Because the failure
path only used `acpi_handle_debug()`, nothing was visible in normal dmesg.

### 3.3 `mclk` was never obtained

`struct gc5035` had an `mclk` pointer, but no `devm_clk_get()` was ever called.
The code only did:

```c
ret = clk_set_rate(gc5035->mclk, 192000000UL); /* NULL pointer clk */
...
gc5035->mclk_rate = clk_get_rate(gc5035->mclk); /* returns 0 */
```

This produced the `mclk rate set to 0 instead of requested 192000000`
warning, and the sensor clock was never enabled through the kernel clock
framework.

### 3.4 Wrong regulator supplies / regulators never enabled

The driver requested:

- `iovdd` via `devm_regulator_get()`,
- `dvdd12` and `avdd21` via `devm_regulator_bulk_get(),

none of which exist on this board (they resolve to dummy regulators and log
warnings). It never requested the real `avdd` regulator that `int3472` exposes
and never called `regulator_enable()` on anything.

### 3.5 `ipu_bridge` did not list `GCTI5035`

`ipu_bridge` only creates software nodes, graph endpoints and the
`secondary` fwnode for sensors listed in its static
`ipu_supported_sensors[]` table. `GCTI5035` was missing, so even a working
sensor driver had no fwnode endpoint / no async connection to `intel-ipu6`.
The `gc5035` driver's V4L2 async registration needs the sensor fwnode graph
endpoint to connect to the IPU6 ISYS notifier.

---

## 4. Changes that made GC5035 work

### 4.1 `gc5035.c`

Original file: `drivers/media/i2c/gc5035.c` from Intel's `ipu6-drivers`
Fixed source: `src/gc5035.c`
Patch: `patches/gc5035-standard-int3472-legacy-fallback.patch`

The patch:

- **Removed** the broken custom INT3472 `_DEP`/`CLDB`/`_DSM`/`pwren`/`pled`
  power code and the unused dummy supplies `iovdd`, `dvdd12`, `avdd21`.
- Added standard resource acquisition in `gc5035_probe()`:
  - `gc5035->avdd_supply = devm_regulator_get(dev, "avdd");`
  - `gc5035->mclk = devm_clk_get(dev, NULL);`
  - `gc5035->reset_gpio = devm_gpiod_get_optional(dev, "reset",
    GPIOD_OUT_LOW);`
  - logs the actual clock rate with `dev_info()` (`19200000 Hz` on this board).
- Added `gc5035_power_on()` / `gc5035_power_off()`:
  - put sensor in reset,
  - `regulator_enable(avdd)`, short delay,
  - `clk_prepare_enable(mclk)` (this calls `int3472`'s clock provider, which
    performs the ACPI `_DSM` CLKC/CLKF sequence),
  - short delay, release reset, `msleep(5)`,
  - reverse order on power off.
- Replaced all `gc5035_set_power(1/0)` calls with `gc5035_power_on()` /
  `gc5035_power_off()` in probe, stream start/stop and error paths.
- `gc5035_probe()` now powers the sensor for the sensor ID check, registers the
  async subdev, then powers it down; stream start powers it back on.

**Note on MCLK frequency:** the driver comments and register tables mention
`Xclk 24Mhz`, but the firmware `SSDB` reports and the INT3472 clock provider
generates **19.2 MHz** (`19200000`). The sensor ID check, V4L2 controls, MIPI
streaming and image capture all work at 19.2 MHz on this board. A later
quality/timing pass may still want to confirm whether the PLL register settings
should be adjusted for 19.2 MHz or whether the current fixed tables are
intended for this module; at the moment frames are valid and colors are
correct after auto-exposure settles.

### 4.2 `ipu-bridge.c`

File in kernel headers/build: in-tree `drivers/media/pci/intel/ipu-bridge.c`
Reference patch against upstream Linux v7.0:
`patches/ipu-bridge-add-gcti-sensors.patch` (not applied by the final package)

```diff
 static const struct ipu_sensor_config ipu_supported_sensors[] = {
+	/* GalaxyCore GC5035 */
+	IPU_SENSOR_CONFIG("GCTI5035", 1, 438000000),
 	/* Himax HM11B1 */
 	IPU_SENSOR_CONFIG("HIMX11B1", 1, 384000000),
```

That is the entire source change. `438000000` Hz (`438 MHz`) is the single
link frequency advertised by the `gc5035` driver (`GC5035_DATA_LANES = 2`,
`MIPI_FREQ = 438000000`). Lanes, CSI-2 port, MCLK speed, rotation and
orientation are read generically by `ipu_bridge` from the sensor's `SSDB`.

During live bring-up the patched `ipu-bridge.ko` was temporarily built from
upstream v7.0 `ipu-bridge.c` + this line because the kernel headers do not
include the `.c` source. That temporary module was installed over the in-tree
module for testing. The final package does **not** override `ipu-bridge`:
instead, the separate board-scoped `gcti_bridge` module creates the graph (see
section 10), avoiding kernel-version-coupled replacement and preserving other
sensors' support.

### 4.3 Module signing (Secure Boot)

Secure Boot is enabled. The system has an enrolled local MOK key:

- private key: `/var/lib/shim-signed/mok/MOK.priv` (root-only)
- certificate: `/var/lib/shim-signed/mok/MOK.der`
- subject: `CN=ubuntu Secure Boot Module Signature key`
- SHA1 fingerprint: `42:db:b8:a3:64:cc:e1:33:0b:ac:89:6a:59:c4:34:0e:79:03:c2:71`

The patched modules were signed with the kernel's `sign-file`:

```sh
/usr/src/linux-headers-7.0.0-48-generic/scripts/sign-file \
    sha512 /var/lib/shim-signed/mok/MOK.priv \
    /var/lib/shim-signed/mok/MOK.der module.ko
```

then compressed with `zstd` and copied to their module locations. This works
without disabling Secure Boot. Do not commit/copy the MOK private key anywhere;
the installer should use it only locally when present.

### 4.4 Module installation and signing during bring-up

During bring-up the fixed modules were signed with the local MOK key (see 4.3),
compressed with `zstd`, and temporarily installed over the in-tree / OOT
modules; original modules were saved in a local backup outside the repository.
The final package instead builds its modules through DKMS into
`/lib/modules/<kver>/updates/dkms/`, leaves the in-tree `ipu-bridge` in place,
and keeps all sources and installation logic in this repository.

---

## 5. Debugging and live-testing details (including the `INT3472` rebind trap)

Initial root diagnostics collected:

- ACPI tables (`acpidump` / `iasl -d`) collected locally for analysis (not part of this repository)
- `/sys/kernel/debug/gpio` while INT3472 was bound: only GPIO 78 and 335 were
  claimed as `avdd` outputs low, plus unrelated touchpad IRQ on 321.
- `/sys/kernel/debug/clk/clk_summary`: `INT3472:01-clk` and `INT3472:02-clk`
  both 19.2 MHz, initially unused.
- `i2cdetect -y 4` / `-y 1` saw nothing because the sensors were unpowered.

During diagnostics the INT3472 platform devices were unbound and rebound. This
revealed an important behavior of in-tree `intel_skl_int3472_discrete`:

- after a successful probe, `int3472_discrete` calls
  `acpi_dev_clear_dependencies(adev)`;
- that consumes/deletes the ACPI `_DEP` entries that
  `acpi_dev_get_next_consumer_dev()` uses;
- therefore a later manual rebind fails with
  `INT3472 seems to have no dependents`, and the regulator/clock resources are
  not recreated until reboot.

To continue live testing without rebooting, a temporary helper module (not
part of this repository) was written. It finds the sensor's `_DEP`, finds the
associated `INT3472`, reads `CLDB`, fills a
`struct int3472_discrete_device`, and calls the exported
`int3472_discrete_parse_crs()` to recreate the `avdd` regulator, clock and GPIO
lookups for `GCTI5035:00` and `GCTI8034:00`.

The first version of that helper repeated the same `acpi_evaluate_reference()`
bool/`acpi_status` mistake as the OLD gc5035 driver and failed with `AE_ERROR`;
fixing it to `if (!acpi_evaluate_reference(...))` made it work.

The temporary restore helper is only needed for that broken session. After a
clean reboot, `int3472-discrete` binds normally (its `_DEP` entries exist at
boot) and no helper module is loaded or needed. Do not unload the helper in the
old session before rebooting; after reboot everything comes up normally. The
current boot (verified after reboot) has INT3472 bound normally, no restore
helper loaded, and the camera works.

The temporary live-test installer and log used during the bring-up session were
local debug artifacts and are not part of this repository.

---

## 6. Verification / successful capture

After the driver and bridge fixes, with INT3472 resources present:

- `gc5035 i2c-GCTI5035:00: mclk rate is 19200000 Hz`
- I2C client `i2c-GCTI5035:00` bound to `gc5035`
- sensor subdev appears: `v4l-subdev4` = `gc5035 4-003f`
- `ipu_bridge`: `Found supported sensor GCTI5035:00` / `Connected 1 cameras`
  (observed while testing the temporary `ipu-bridge` override)
- `libcamerasrc` capture command produced frames (2560×1600) and a valid
  non-black image:
  ```sh
  timeout 5 gst-launch-1.0 -e libcamerasrc ! videoconvert ! jpegenc \
      ! multifilesink location=/tmp/cam-%03d.jpg
  ```
  The first captured frame can be dark/black while exposure settles; later
  frames showed the room/ceiling lamp correctly. No sample image is stored in
  this repository; capture can be verified with `scripts/verify.sh --capture`.

### Userspace / camera-app issue found later

The kernel driver worked, but GUI/VLC attempts initially failed:

- **VLC opening `/dev/video0`**: does not work on Intel IPU6. `/dev/video0` is
  a raw ISYS capture node; it requires the libcamera media-pipeline setup and
  is not a generic UVC camera. VLC's V4L2 demuxer gets
  `VIDIOC_S_PARM: Inappropriate ioctl` and `VIDIOC_STREAMON: ... Link has been
  severed`. VLC has no libcamera input plugin. Use `qcam`, `libcamerasrc` or
  the Camera app instead.
- **GNOME Snapshot (Camera) black screen**: Snapshot uses the xdg portal
  Camera → PipeWire path. WirePlumber logged
  `Failed to open media device at /dev/media0: Permission denied` early at
  session startup, skipped the libcamera monitor, and only exported the raw
  `ipu6 [v4l2]` nodes. PipeWire's `spa.v4l2` then failed on `/dev/video0` the
  same way as VLC.
  - Cause: the desktop user was not in the `video` group; access relied on
    logind's uaccess ACL, and WirePlumber could race before the ACL was applied
    (especially after module/device reloads).
  - Temporary fix in an already running session:
    ```sh
    systemctl --user restart wireplumber
    ```
    After the restart `wireplumber` sees `/dev/media0` and exposes
    `gc5035 [libcamera]` in `wpctl status`.
  - Verified PipeWire source capture:
    ```sh
    gst-launch-1.0 -v pipewiresrc ! videoconvert ! fakesink num-buffers=5
    ```
    produced 640×480 frames successfully.
  - Permanent fix for the desktop user:
    ```sh
    sudo usermod -aG video "$USER"
    ```
    followed by re-login/reboot. After that the user is in the `video` group,
    WirePlumber opens `/dev/media0` correctly and the Camera app works. (Group
    membership requires a re-login/reboot.)

### Harmless libcamera warnings

libcamera 0.7.0 logs warnings for `gc5035 4-003f`:

- missing V4L2 selection/rectangle support (`Unable to get rectangle ...`),
- `The sensor kernel driver needs to be fixed`,
- no static sensor properties (`No static properties available for 'gc5035'`),
- no `gc5035.yaml` IPA config / no GC5035 sensor helper (falls back to simple
  uncalibrated IPA).

These did not prevent streaming or reasonable color/exposure. A tuned GC5035
libcamera sensor helper/properties file would be a separate userspace quality
improvement.

---

## 7. Useful diagnostic commands

```sh
# Hardware / ACPI
cat /sys/class/dmi/id/{sys_vendor,product_name,product_version,board_name,board_version}
lspci -nn | grep -E '00:05.0|Multimedia'
for d in /sys/bus/acpi/devices/*; do h=$(cat $d/hid 2>/dev/null); \
  case "$h" in INT3472|GCTI*|OVTI*) echo "$(basename $d) $h status=$(cat $d/status) path=$(cat $d/path)";; esac; done

# Module / device state
modinfo -n gc5035; modinfo -n ipu_bridge
modinfo gc5035 | grep -E 'signer|sig_key|vermagic'
ls -l /sys/bus/i2c/devices/i2c-GCTI5035:00/driver
for f in /sys/class/video4linux/*/name; do echo "$(basename $(dirname $f)): $(cat $f)"; done
journalctl -k -b | grep -iE 'gc5035|ipu|int3472|gc5035|Found supported|Connected'

# Root debugfs (needs root)
cat /sys/kernel/debug/gpio
grep -A3 INT3472 /sys/kernel/debug/clk/clk_summary
for r in /sys/class/regulator/regulator.*; do \
  [ -e "$r/name" ] && echo "$(cat $r/name) state=$(cat $r/state) users=$(cat $r/num_users)"; done

# Userspace / PipeWire
wpctl status
systemctl --user restart wireplumber
gst-launch-1.0 -e libcamerasrc ! videoconvert ! jpegenc ! multifilesink location=/tmp/cam-%03d.jpg
gst-launch-1.0 -v pipewiresrc ! videoconvert ! fakesink num-buffers=5
cam -l
```

Build command used for the out-of-tree modules:

```sh
make -C /lib/modules/$(uname -r)/build M=$PWD modules
```

Signing/install flow: `scripts/sign-file sha512 MOK.priv MOK.der module.ko`,
`zstd -19 module.ko -o module.ko.zst`, copy into `/lib/modules/...`, `depmod -a`.

---

## 8. Repository layout

```text
.
├── README.md
├── LICENSE                         GPL-2.0
├── Makefile
├── dkms.conf
├── src/
│   ├── gc5035.c                    # fixed GC5035 sensor driver
│   ├── gc8034.c                    # GC8034 sensor driver
│   └── gcti_bridge.c               # board-scoped fwnode graph bridge
├── modprobe.d/
│   └── gcti-camera.conf            # softdeps for load ordering
├── scripts/
│   ├── install.sh
│   ├── uninstall.sh
│   └── verify.sh
├── patches/
│   ├── gc5035-standard-int3472-legacy-fallback.patch
│   └── ipu-bridge-add-gcti-sensors.patch
├── debian/
│   └── ...
└── docs/
    └── BRINGUP_NOTES.md            # this document
```

The repository contains only source, packaging, scripts and documentation;
build outputs (`*.ko`, `*.o`, module metadata), local backups, ACPI dumps,
logs and sample images are intentionally not committed.

---

## 9. Known caveats / current state

- GC5035 works. GC8034 support was added in `gcti-camera` 1.1 with
  `src/gc8034.c` and the `GCTI8034` bridge entry; see section 13.
- The local MOK key is installed and Secure Boot remains enabled; modules need
  signing. DKMS signs automatically using `/var/lib/shim-signed/mok/MOK.{priv,der}`
  when available; the direct-install fallback tries `scripts/sign-file` with the
  same MOK or `/var/lib/dkms/mok.*`.
- Both sensors run at 19.2 MHz (`19200000` Hz) as reported by `SSDB`. The old
  GC5035 register-table comments mention 24 MHz and the GC8034 Rockchip BSP
  tables were computed for 24 MHz, but sensor ID, streaming and capture work at
  19.2 MHz on this board. Image quality can still be refined with libcamera
  tuning/profiles; libcamera currently warns about missing rectangle controls
  and has no `gc5035.yaml` / `gc8034.yaml` tuning file.
- `gcti_bridge` is DMI-gated to the CHUWI Hi10 Max (`force=1` overrides for
  experiments). It must load before `intel_ipu6`, `gc5035` and `gc8034` via the
  installed modprobe softdeps; a reboot is required after installation.
- `gcti_bridge` pins its module refcount while its fwnode graph is referenced,
  so uninstall also requires a reboot.
- Direct `/dev/video0` access (e.g. VLC) is not supported on IPU6; use
  libcamera-based applications/pipelines.
- Kernel updates rebuild the package through DKMS. The package is verified on
  kernel `7.0.0-48-generic`; if a future kernel changes `ipu-bridge` internals,
  the bridge source may need an update.

---

## 10. Package design and rationale

1. **`gc5035.c` (sensor driver)** uses the mainline `INT3472` resource model:
   `avdd` regulator, clock provider and optional `reset` GPIO, with a proper
   power-on/off sequence. It keeps a legacy fallback for older Intel-patched
   `INT3472` systems (`_DEP`/`CLDB`/`_DSM` clock plus `pwren`/`pled` GPIOs and
   optional legacy supplies), and prefers the standard path when `avdd` is
   present.
2. **`gc8034.c` (sensor driver)** uses the mainline `INT3472` resources
   (`avdd`/`dvdd`/`dovdd` supplies, clock, optional `reset` and `powerdown`
   GPIOs) and a 4-lane CSI-2 endpoint with a 268.8 MHz link frequency
   (`19.2 MHz × 14`). It is imported from the upstream-targeted GC8034 driver
   by Nicola Fiorillo (GPL-2.0; register tables from the Rockchip BSP) and
   includes V4L2 CCI, exposure/gain/crop controls, runtime PM and system
   suspend/resume. The source has a small `LINUX_VERSION_CODE` guard for the
   V4L2 `get_selection()` signature change in Linux 7.4.
3. **`gcti_bridge.c` (board-scoped mini bridge)** creates the software-node
   fwnode graphs for the active board sensors (`GCTI5035` at 438 MHz and
   `GCTI8034` at 268.8 MHz) and attaches them before `intel_ipu6` probes:
   - DMI-gated to the CHUWI Hi10 Max; `force=1` allows experiments elsewhere;
   - uses the kernel's `software_node` / fwnode graph APIs and the exported
     `ipu_bridge_parse_ssdb()` helper from the in-tree `ipu-bridge` module;
   - does not replace `ipu-bridge.ko`, so it avoids losing distro/kernel
     `ipu-bridge` updates or other sensor support;
   - supports both sensors in one fwnode graph; lanes, link, clock speed,
     rotation and orientation come from each sensor's ACPI `SSDB`.
   Why not add the sensor endpoint after `intel-ipu6` probes? In v7.0,
   `intel-ipu6` probe calls `ipu_bridge_init()` before creating the ISYS
   auxiliary device, and ISYS then parses the IPU6 fwnode graph once and
   registers its V4L2 async notifier with the endpoints present at that time.
   Adding endpoints later would require mutating a registered software-node
   graph (no public API) and rebinding ISYS to rerun notifier setup — fragile
   and not viable.
4. **Packaging** is distro-independent: `Makefile`, `dkms.conf`,
   `modprobe.d` softdeps and `scripts/install.sh` / `uninstall.sh`. The
   installer prefers DKMS, falls back to a direct out-of-tree build, signs
   modules when a MOK key is available, installs modprobe softdeps and runs
   `depmod`.

---

## 11. Implementation and verification

The current package is `gcti-camera/1.1` (DKMS) and installs:

- `gc5035.ko.zst`, `gc8034.ko.zst` and `gcti_bridge.ko.zst` under
  `/lib/modules/<kver>/updates/dkms/`, signed with the local MOK key;
- `/etc/modprobe.d/gcti-camera.conf` (or `/usr/lib/modprobe.d/` from the
  `.deb`) with:
  ```text
  softdep intel_ipu6 pre: gcti_bridge
  softdep intel_ipu6_isys pre: gcti_bridge
  softdep gc5035 pre: gcti_bridge
  softdep gc8034 pre: gcti_bridge
  ```

The in-tree `ipu-bridge` module is not overridden; `gcti_bridge` depends on it
for `ipu_bridge_parse_ssdb()`.

Expected boot log (GC8034 link/rotation values come from its SSDB):

```text
gcti_bridge: attached GCTI5035:00 (link=2 lanes=2 mclk=19200000 rotation=0 orientation=0)
gcti_bridge: attached GCTI8034:00 (link=1 lanes=4 mclk=19200000 rotation=0 orientation=1)
gc5035 i2c-GCTI5035:00: using mainline INT3472 resources (avdd + mclk)
gc5035 i2c-GCTI5035:00: mclk rate is 19200000 Hz
intel-ipu6 0000:00:05.0: IPU6-v3[462e] hardware version 5
```

No `Found supported sensor` / `Connected N cameras` line is expected from the
in-tree bridge because `gcti_bridge` provides the graph before `intel_ipu6`
probes.

Verification results (GC5035):

- `gc5035 4-003f` sensor subdevice appears under `/sys/class/video4linux/`;
- `wpctl status` shows `gc5035 [libcamera]` as Video source;
- `libcamerasrc` capture produced 2560x1600 frames (first frame can be black
  while auto-exposure settles; later frames valid);
- `pipewiresrc` capture works (640x480, 5 frames);
- `scripts/verify.sh` checks module paths/load state, both subdevices, recent
  kernel log and PipeWire visibility; `scripts/verify.sh --capture` runs a
  short libcamerasrc capture test per camera.

---

## 12. Final minimal dependency state (verified after reboot for 1.0)

The following unnecessary layers were removed and the camera still works:

- the manual `ipu6-drivers/0.0.0` DKMS (`/usr/src/ipu6-drivers-0.0.0`,
  `/var/lib/dkms/ipu6-drivers`) is gone;
- `/lib/modules/<kver>/updates/dkms/` contains only `gc5035.ko.zst`,
  `gc8034.ko.zst` and `gcti_bridge.ko.zst` from `gcti-camera/1.1` after the
  1.1 upgrade (1.0 had the first two without `gc8034`);
- all Ubuntu `ipu6` extra packages are removed (`dpkg -l` shows no ipu6
  packages);
- `intel-ipu6-psys` is absent (`modinfo -n intel_ipu6_psys` -> not found) and
  was not loaded; the camera still works. `intel_ipu6` depends only on
  `ipu_bridge`; `intel_ipu6_isys` depends on `intel_ipu6` and `ipu_bridge`.

Minimal working stack:

| Layer | Provider |
|---|---|
| `intel-ipu6`, `intel-ipu6-isys`, `ipu-bridge` | base kernel `linux-modules-<kver>` package |
| `gc5035`, `gc8034`, `gcti_bridge` | `gcti-camera/1.1` DKMS package |
| libcamera / PipeWire / WirePlumber | distro userspace packages; desktop user in `video` group |

`modinfo -n` confirmed: `intel_ipu6`, `intel_ipu6_isys` and `ipu_bridge` come
from `/lib/modules/.../kernel/drivers/media/pci/intel/...`; `gc5035`,
`gc8034` and `gcti_bridge` come from `/lib/modules/.../updates/dkms/`;
`intel_ipu6_psys` is not found.

Naming: `gcti-camera` is the DKMS package name; `GCTI` is the ACPI HID prefix
for GalaxyCore camera devices on this platform. The kernel modules are named
`gc5035` and `gc8034` (sensor drivers) and `gcti_bridge` (mini bridge).

---

## 13. GC8034 support added in 1.1 (December 2026)

### What changed around the GC8034

The second camera (`GCTI8034:00` / GC8034) was initially left out of scope.
By August-October 2026 community work produced working out-of-tree GC8034
drivers:

- `nic-fio/chuwi-hi10x1-cameras`: upstream-targeted GC5035/GC8034 driver
  patches for `linux-media`, register tables from the Rockchip BSP, derived
  link frequency and suspend/resume handling.
- `4WaYDp/chuwi-hi10x1-camera-drivers`: a Windows-driver-derived port and a
  full `ipu-bridge` module replacement, less clean and tied to a kernel copy.
- A report on `intel/ipu6-drivers#341` confirmed GC8034 working on a CHUWI
  Hi10 Max N100 (`8086:462e`): I2C address `0x37`, 4 lanes, 19.2 MHz MCLK,
  chip ID `0x8044`, link frequency 268.8 MHz (`19.2 × 14`), only power-enable
  wired, optional VCM `dw9714` at `0x0c`.

Upstream status at the end of 2026: the `GCTI5035` and `GCTI8034` entries have
landed in mainline `ipu-bridge.c` (Linux 7.4 development tree), but the
GC5035/GC8034 sensor drivers are not merged in mainline yet. This package
therefore still provides `src/gc8034.c` and the board-scoped bridge.

### Driver and bridge integration

- `src/gc8034.c`: imported from the upstream-targeted driver by Nicola
  Fiorillo (`nic-fio/chuwi-hi10x1-cameras`, 2026-12-06 series including the
  crop-support patch), GPL-2.0; register tables from the Rockchip BSP
  (copyright Fuzhou Rockchip Electronics Co., Ltd.). Compatibility guards
  were added for the V4L2 `get_selection()`/`set_fmt()`/`set_selection()`
  `client_info` parameter introduced in Linux 7.4.
  On the first 1.1 boot the GC8034 probed (`v4l-subdev5: gc8034 1-0037`) and
  the bridge attached `GCTI8034:00 (link=1 lanes=4 mclk=19200000 rotation=0
  orientation=1)`, but libcamera failed with `Unable to set format on pad
  0/0: Inappropriate ioctl for device` because the base driver patch omitted
  `.set_fmt`. The crop-support patch supplies `set_fmt`/`set_selection`.
  After rebuilding/reinstalling and rebooting, verified on 2026-12-22:
  both `gc5035` and `gc8034` subdevices enumerate, PipeWire lists both
  cameras, and `scripts/verify.sh --capture` captures 5 frames from each via
  `libcamerasrc`. libcamera names the rear camera "Internal back camera"
  (camera ID `\_SB_.PC00.LNK0`); the script resolves the camera ID from the
  ACPI path instead of the model name.
- Driver parameters: chip ID `0x8044`, 4 CSI-2 lanes, 268.8 MHz link
  frequency, 3264x2448 RAW10 output, 19.2 MHz external clock, supplies
  `dovdd`/`dvdd`/`avdd` (mainline INT3472 provides the real `avdd`, the other
  names resolve to dummy supplies), optional `reset`/`powerdown` GPIOs.
- `src/gcti_bridge.c`: added a `GCTI8034` config entry with one link frequency
  (`268800000`); `ipu_bridge_parse_ssdb()` fills lanes, link, MCLK, rotation
  and orientation. Both sensor graphs are attached before `intel_ipu6` probes.
- `modprobe.d/gcti-camera.conf`: added `softdep gc8034 pre: gcti_bridge` so
  the GC8034 driver never probes before its endpoint exists.
- `Makefile`, `dkms.conf`, `.deb` packaging, version `1.1`, and
  `scripts/verify.sh` updated for all three modules and both sensors.

### Verification checklist for 1.1

After installing 1.1 and rebooting:

```sh
sh scripts/verify.sh --capture
journalctl -k -b | grep -E 'gcti_bridge|gc5035|gc8034'
wpctl status
cam -l
```

Look for both `gcti_bridge: attached GCTI5035:00 ...` and
`gcti_bridge: attached GCTI8034:00 ...`, the `gc5035`/`gc8034` V4L2
subdevices and both PipeWire sources. If GC8034 fails to probe, check the
`gcti_bridge` attachment line, the SSDB lane count and link frequency, and
whether `gc8034` attempted to probe before the bridge (a reboot after
installing 1.1 is required).

### Optional follow-up

- The `dw9714` VCM at `0x0c` is not automatically bound; autofocus can be
  added later if needed.
- libcamera tuning/helper for GC8034 (black level and analogue gain curve)
  from the `nic-fio` project can be adapted for better image quality, but
  capture works with the simple uncalibrated IPA.
- Suspend/resume behavior is implemented in `src/gc8034.c`; test system
  suspend on the tablet.
