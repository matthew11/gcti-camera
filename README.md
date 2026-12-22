# gcti-camera

> [!IMPORTANT]
> **LLM-assisted project:** This package, its documentation, and the
> bring-up notes were developed with the assistance of an LLM-based coding
> agent (OpenCode / DeepSeek V4.1 Flash), under human direction, hardware
> testing, and validation. Review and test the code on your own hardware
> before relying on it.

Linux kernel support for the GalaxyCore GC5035 and GC8034 cameras on the
CHUWI Hi10 Max (Intel Alder Lake-N, IPU6-v3, ACPI HIDs `GCTI5035` and
`GCTI8034`) using a portable DKMS/Makefile package.

The package is called `gcti-camera` because `GCTI` is the ACPI HID prefix of
the GalaxyCore camera sensors on this platform family. The kernel modules
provided by the package are:

- `gc5035` — fixed GC5035 sensor driver;
- `gc8034` — GC8034 sensor driver;
- `gcti_bridge` — board-specific Intel IPU6 fwnode graph bridge.

## Status and scope

- **Working:** GC5035 front camera (`GCTI5035:00`, module ID `CJAK519`,
  I2C address `0x3f`), 2560x1600 capture through libcamera and PipeWire.
- **Working (added in 1.1):** GC8034 rear camera (`GCTI8034:00`, chip ID
  `0x8044`, I2C address `0x37`, 4 CSI-2 lanes, 19.2 MHz MCLK, 268.8 MHz link
  frequency), 3264x2448 capture. The driver is based on the Rockchip BSP
  register tables and the upstream-targeted GC8034 driver by Nicola Fiorillo.
  libcamera exposes it as "Internal back camera" with camera ID
  `\_SB_.PC00.LNK0`; both cameras capture through `libcamerasrc` / PipeWire.
- **Tested on:** CHUWI Hi10 Max, Ubuntu 26.04, kernel `7.0.0-48-generic`,
  Secure Boot enabled.
- **Not supported:** VLC opening `/dev/video0` directly. `/dev/video0` is a raw
  IPU6 ISYS capture node; it must be configured through libcamera. Use
  libcamera-based applications (`qcam`, GNOME Snapshot/Camera, GStreamer
  `libcamerasrc`/`pipewiresrc`).

## How it works

The original out-of-tree GC5035 driver expected an older Intel-patched
`INT3472` interface (`_DEP`/`CLDB`/`_DSM` plus `pwren`/`pled` GPIOs) and did
not use the mainline `INT3472` resources exposed on this tablet. It also had a
wrong return-value check for `acpi_evaluate_reference()`, left `mclk` NULL,
requested non-existent regulator supplies and never enabled the real `avdd`
supply.

This package replaces that behavior with three modules:

1. **`gc5035`** uses the mainline `INT3472` resources:
   - `avdd` regulator,
   - clock provider via `devm_clk_get_optional(dev, NULL)`,
   - optional `reset` GPIO,
   - a proper power-on/off sequence.
   A legacy fallback path is kept for older Intel-patched `INT3472` style
   systems (`_DEP` + `CLDB` + `_DSM` clock + `pwren`/`pled` GPIOs and optional
   legacy supplies).
2. **`gc8034`** uses the mainline `INT3472` resources and the ACPI-provided
   fwnode endpoint:
   - `avdd`/`dvdd`/`dovdd` regulators and the sensor clock,
   - optional `reset` and `powerdown` GPIOs,
   - 4-lane MIPI CSI-2, 268.8 MHz link frequency (`19.2 MHz × 14`),
   - V4L2 CCI registers, analogue gain, exposure, vertical blanking and crop
     controls, runtime PM and system suspend/resume handling.
   The GC8034 has no public datasheet; its register sequences come from the
   GPL-2.0 Rockchip BSP driver, with chip ID `0x8044` and a measured 24 fps at
   19.2 MHz.
3. **`gcti_bridge`** creates the software-node fwnode graphs for the active
   board sensors and attaches them before `intel_ipu6` probes:
   - `GCTI5035`: link frequency 438 MHz (2 lanes),
   - `GCTI8034`: link frequency 268.8 MHz (4 lanes),
   - lanes, port/link, clock speed, rotation and orientation are parsed
     generically from each sensor's ACPI `SSDB`.
   It is DMI-gated to the CHUWI Hi10 Max; the `force=1` module parameter
   allows experiments on other `GCTI` systems.

The in-tree `ipu-bridge` module is **not** replaced. `gcti_bridge` only uses
its exported `ipu_bridge_parse_ssdb()` symbol. Creating the graph before
`intel_ipu6` probes makes the in-tree `ipu_bridge_init()` see an existing graph
and return early, which is why the mini bridge is scoped to this board.

Newer mainline kernels (7.4+) already carry the `GCTI5035` and `GCTI8034`
entries in `ipu-bridge`, but the GC8034 sensor driver is not yet in mainline.
This package therefore still provides both sensor drivers and the bridge for
kernels such as `7.0.0-48-generic`.

## Verified minimal dependency stack

No `ipu6-drivers` DKMS, Ubuntu `ipu6` extra packages, or `intel-ipu6-psys` are
required. The working setup is:

| Layer | Provider |
|---|---|
| `intel-ipu6`, `intel-ipu6-isys`, `ipu-bridge` | base kernel modules (`linux-modules-<kver>`) |
| `gc5035`, `gc8034`, `gcti_bridge` | this package (`gcti-camera/1.1` via DKMS) |
| libcamera / PipeWire / WirePlumber | distro userspace packages |

`intel-ipu6` depends on `ipu-bridge`, and `intel-ipu6-isys` depends on
`intel-ipu6`. `intel-ipu6-psys` is optional/absent in the verified setup.

### Requirements

- Linux kernel with in-tree Intel IPU6 support (`intel-ipu6`,
  `intel-ipu6-isys`) and `CONFIG_IPU_BRIDGE` (module or built-in).
- Kernel headers/build tree at `/lib/modules/$(uname -r)/build`.
- `libcamera` and PipeWire/WirePlumber for the camera application.
- The desktop user should be in the `video` group so WirePlumber can open
  `/dev/media0` reliably at boot:
  ```sh
  sudo usermod -aG video "$USER"
  ```
  Then log out/in or reboot. If a camera is missing after login, restarting
  `systemctl --user restart wireplumber` re-enumerates libcamera.
- Secure Boot: modules need a valid signature. DKMS signs with the enrolled
  local MOK on Debian/Ubuntu (`/var/lib/shim-signed/mok/MOK.{priv,der}`). The
  direct-install fallback also tries `scripts/sign-file` with that MOK or
  `/var/lib/dkms/mok.*`.

## Installation

### Debian / Ubuntu `.deb` (convenience package)

Each `v*` tag release builds `gcti-camera-dkms_1.1_all.deb` in a fresh
`debian:trixie-slim` container through GitHub Actions. The package is
smoke-tested (install, verify files and DKMS registration, remove) in that
container and attached to the GitHub Release together with `SHA256SUMS`.
Download the `.deb` from the Releases page and install it with:

```sh
sudo apt install ./gcti-camera-dkms_1.1_all.deb
sudo reboot
```

The package installs the same DKMS source tree under
`/usr/src/gcti-camera-1.1/` and the modprobe softdeps to
`/usr/lib/modprobe.d/gcti-camera.conf`. Its post-install script registers
`gcti-camera/1.1` with DKMS and, if kernel headers for the running kernel are
present, builds and installs the modules immediately. Keep the kernel headers
installed so DKMS can rebuild the modules automatically after kernel updates.
If headers were missing during install, install them and run:

```sh
sudo dkms autoinstall
```

To remove the package:

```sh
sudo apt remove gcti-camera-dkms
sudo reboot
```

To build the `.deb` locally on Debian/Ubuntu:

```sh
sudo apt install build-essential debhelper dpkg-dev
dpkg-buildpackage -us -uc -b
# resulting package: ../gcti-camera-dkms_1.1_all.deb
```

### Script installer

```sh
sudo sh scripts/install.sh
sudo reboot
```

The installer uses DKMS if available, otherwise performs a direct out-of-tree
build, signs the modules when a MOK key is available, removes older
`gcti-camera` DKMS installations, installs the modprobe softdeps to
`/etc/modprobe.d/gcti-camera.conf` and runs `depmod`.

A reboot is required so `gcti_bridge` loads before `intel_ipu6`, `gc5035` and
`gc8034`.

## Verification

```sh
sh scripts/verify.sh
sh scripts/verify.sh --capture   # also run a short libcamerasrc capture per camera
```

The script checks the module paths/load state, both sensor subdevices, the
PipeWire sources and, with `--capture`, a short GStreamer capture from each
camera.

Manual checks:

```sh
dkms status
lsmod | grep -E 'gcti_bridge|gc5035|gc8034|ipu_bridge|intel_ipu6'
modinfo -n gc5035
modinfo -n gc8034
modinfo -n gcti_bridge
journalctl -k -b | grep -E 'gcti|gc5035|gc8034'
wpctl status   # Video -> Sources should show gc5035 and gc8034
cam -l         # GC5035 plus the rear camera (shown as "Internal back camera")
```

Expected boot log:

```text
gcti_bridge: attached GCTI5035:00 (link=2 lanes=2 mclk=19200000 rotation=0 orientation=0)
gcti_bridge: attached GCTI8034:00 (link=1 lanes=4 mclk=19200000 rotation=0 orientation=1)
gc5035 i2c-GCTI5035:00: using mainline INT3472 resources (avdd + mclk)
gc5035 i2c-GCTI5035:00: mclk rate is 19200000 Hz
intel-ipu6 0000:00:05.0: IPU6-v3[462e] hardware version 5
```

The GC8034 driver does not print an informational line on successful probe;
the `gcti_bridge: attached GCTI8034:00` line, the `gc8034` subdevice and
successful capture are the indicators that it bound. libcamera displays the
rear camera as "Internal back camera" with ID `\_SB_.PC00.LNK0`.

## Uninstall

```sh
sudo sh scripts/uninstall.sh
sudo reboot
```

The loaded `gcti_bridge` module is intentionally refcount-pinned while its
fwnode graph is referenced. A reboot is needed to unload it and release the
graph.

## Repository layout

```text
.
├── README.md
├── LICENSE                         GPL-2.0
├── Makefile
├── dkms.conf
├── src/
│   ├── gc5035.c
│   ├── gc8034.c
│   └── gcti_bridge.c
├── modprobe.d/
│   └── gcti-camera.conf
├── scripts/
│   ├── install.sh
│   ├── uninstall.sh
│   └── verify.sh
├── patches/
│   ├── gc5035-standard-int3472-legacy-fallback.patch
│   └── ipu-bridge-add-gcti-sensors.patch
├── debian/
│   ├── control
│   ├── changelog
│   ├── copyright
│   ├── rules
│   ├── source/format
│   ├── gcti-camera-dkms.install
│   ├── gcti-camera-dkms.postinst
│   └── gcti-camera-dkms.prerm
├── .github/
│   └── workflows/
│       └── deb-release.yml
└── docs/
    └── BRINGUP_NOTES.md
```

`docs/BRINGUP_NOTES.md` contains the full hardware investigation, root causes,
ACPI/GPIO/clock details, debugging trail and verification results.

`.github/workflows/deb-release.yml` builds and smoke-tests the `.deb` in a
`debian:trixie-slim` container on pushes and pull requests; for `v*` tags it
also creates a GitHub Release with the `.deb` and its checksum.

## Known notes and limitations

- Both sensors use the 19.2 MHz (`19200000` Hz) clock reported by `SSDB`.
  The GC5035 register-table comments mention 24 MHz and the GC8034 Rockchip
  tables were computed for 24 MHz, but both work at 19.2 MHz on this board
  (GC8034: 268.8 MHz link frequency, 24 fps).
- The GC8034 has no public datasheet or mainline driver yet. Its register
  sequence is from the Rockchip BSP; the exposure/analogue-gain behaviour and
  crop limits should be considered experimental until more hardware testing
  is done.
- libcamera has no `gc5035.yaml` or `gc8034.yaml` tuning file yet and may warn
  about missing sensor rectangle controls; capture works with the simple
  uncalibrated IPA. GC8034 image quality/colour tuning can be refined later.
- The GC8034 VCM (`dw9714` at I2C address `0x0c`) is not automatically bound
  by this package; autofocus is not enabled by default. Capture does not
  require the VCM.
- `gcti_bridge` is DMI-gated and intentionally board-scoped. Do not load it on
  unrelated systems unless testing with `force=1`.
- Kernel updates require a rebuild through DKMS (handled by `install.sh` or
  the `gcti-camera-dkms` `.deb`, provided kernel headers are installed).
  `src/gc8034.c` has a kernel-version guard for the V4L2 `get_selection()`
  signature change in Linux 7.4; if a future kernel changes APIs again, the
  driver may need a small compatibility update.

## License and credits

GPL-2.0. See `LICENSE`.

`src/gc5035.c` is based on the GalaxyCore GC5035 driver from Intel's
`ipu6-drivers` project (copyright Bitland, Google and Intel; authors Liang
Wang, Hao He, Xingyu Wu and Tomasz Figa), modified to use mainline `INT3472`
resources and retain a legacy fallback.

`src/gc8034.c` is based on the GC8034 driver by Nicola Fiorillo
(https://github.com/nic-fio/chuwi-hi10x1-cameras, GPL-2.0), whose register
tables come from the Rockchip BSP driver (copyright Fuzhou Rockchip
Electronics Co., Ltd.). The source is imported with attribution and a small
kernel-version compatibility guard for `get_selection()`.

`src/gcti_bridge.c` is based on the software-node graph construction approach
of the Linux kernel `drivers/media/pci/intel/ipu-bridge.c` (Dan Scally,
GPL-2.0). It uses the exported `ipu_bridge_parse_ssdb()` helper from the
in-tree `ipu-bridge` module.
