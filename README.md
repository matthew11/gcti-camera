# gcti-camera

> [!IMPORTANT]
> **LLM-assisted project:** This package, its documentation, and the
> bring-up notes were developed with the assistance of an LLM-based coding
> agent (OpenCode / DeepSeek V4.1 Flash), under human direction, hardware
> testing, and validation. Review and test the code on your own hardware
> before relying on it.

Linux kernel support for the GalaxyCore GC5035 camera on the CHUWI Hi10 Max
(Intel Alder Lake-N, IPU6-v3, ACPI HID `GCTI5035`) using a portable
DKMS/Makefile package.

The package is called `gcti-camera` because `GCTI` is the ACPI HID prefix of
the GalaxyCore camera sensors on this platform family. The kernel modules
provided by the package are:

- `gc5035` — fixed GC5035 sensor driver;
- `gcti_bridge` — board-specific Intel IPU6 fwnode graph bridge.

## Status and scope

- **Working:** GC5035 camera (`GCTI5035:00`, module ID `CJAK519`, I2C address
  `0x3f`), 2560x1600 capture through libcamera and PipeWire.
- **Not supported yet:** the second sensor (`GCTI8034`, GC8034). That is
  explicitly out of scope for this first release.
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

This package replaces that behavior with two modules:

1. **`gc5035`** uses the mainline `INT3472` resources:
   - `avdd` regulator,
   - clock provider via `devm_clk_get_optional(dev, NULL)`,
   - optional `reset` GPIO,
   - a proper power-on/off sequence.
   A legacy fallback path is kept for older Intel-patched `INT3472` style
   systems (`_DEP` + `CLDB` + `_DSM` clock + `pwren`/`pled` GPIOs and optional
   legacy supplies).
2. **`gcti_bridge`** creates the software-node fwnode graph for the GC5035
   endpoint (link frequency 438 MHz, parsed from ACPI `SSDB`) and attaches it
   before `intel_ipu6` probes. It is DMI-gated to the CHUWI Hi10 Max; the
   `force=1` module parameter allows experiments on other `GCTI5035` systems.

The in-tree `ipu-bridge` module is **not** replaced. `gcti_bridge` only uses
its exported `ipu_bridge_parse_ssdb()` symbol. Creating the graph before
`intel_ipu6` probes makes the in-tree `ipu_bridge_init()` see an existing graph
and return early, which is why the mini bridge is scoped to this board.

## Verified minimal dependency stack

No `ipu6-drivers` DKMS, Ubuntu `ipu6` extra packages, or `intel-ipu6-psys` are
required. The working setup is:

| Layer | Provider |
|---|---|
| `intel-ipu6`, `intel-ipu6-isys`, `ipu-bridge` | base kernel modules (`linux-modules-<kver>`) |
| `gc5035`, `gcti_bridge` | this package (`gcti-camera/1.0` via DKMS) |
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
  Then log out/in or reboot. If the camera is missing after login, restarting
  `systemctl --user restart wireplumber` re-enumerates libcamera.
- Secure Boot: modules need a valid signature. DKMS signs with the enrolled
  local MOK on Debian/Ubuntu (`/var/lib/shim-signed/mok/MOK.{priv,der}`). The
  direct-install fallback also tries `scripts/sign-file` with that MOK or
  `/var/lib/dkms/mok.*`.

## Installation

### Debian / Ubuntu `.deb` (convenience package)

Each `v*` tag release builds `gcti-camera-dkms_1.0_all.deb` in a fresh
`debian:trixie-slim` container through GitHub Actions. The package is
smoke-tested (install, verify files and DKMS registration, remove) in that
container and attached to the GitHub Release together with `SHA256SUMS`.
Download the `.deb` from the Releases page and install it with:

```sh
sudo apt install ./gcti-camera-dkms_1.0_all.deb
sudo reboot
```

The package installs the same DKMS source tree under
`/usr/src/gcti-camera-1.0/` and the modprobe softdeps to
`/usr/lib/modprobe.d/gcti-camera.conf`. Its post-install script registers
`gcti-camera/1.0` with DKMS and, if kernel headers for the running kernel are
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
# resulting package: ../gcti-camera-dkms_1.0_all.deb
```

### Script installer

```sh
sudo sh scripts/install.sh
sudo reboot
```

The installer uses DKMS if available, otherwise performs a direct out-of-tree
build, signs the modules when a MOK key is available, installs the modprobe
softdeps to `/etc/modprobe.d/gcti-camera.conf` and runs `depmod`.

A reboot is required so `gcti_bridge` loads before `intel_ipu6` and `gc5035`.

## Verification

```sh
sh scripts/verify.sh
sh scripts/verify.sh --capture   # also run a short libcamerasrc capture
```

The script checks the module paths/load state, the `gc5035` subdevice, the
PipeWire source and, with `--capture`, a short GStreamer capture.

Manual checks:

```sh
dkms status
lsmod | grep -E 'gcti_bridge|gc5035|ipu_bridge|intel_ipu6'
modinfo -n gc5035
modinfo -n gcti_bridge
journalctl -k -b | grep -E 'gcti|gc5035'
wpctl status   # Video -> Sources should show gc5035
```

Expected boot log:

```text
gcti_bridge: attached GCTI5035:00 (link=2 lanes=2 mclk=19200000 rotation=0 orientation=0)
gc5035 i2c-GCTI5035:00: using mainline INT3472 resources (avdd + mclk)
gc5035 i2c-GCTI5035:00: mclk rate is 19200000 Hz
intel-ipu6 0000:00:05.0: IPU6-v3[462e] hardware version 5
```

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
│   └── gcti_bridge.c
├── modprobe.d/
│   └── gcti-camera.conf
├── scripts/
│   ├── install.sh
│   ├── uninstall.sh
│   └── verify.sh
├── patches/
│   ├── gc5035-standard-int3472-legacy-fallback.patch
│   └── ipu-bridge-add-gcti5035.patch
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

- The sensor clock is 19.2 MHz (`19200000` Hz) as reported by `SSDB`.
  The driver's register tables were originally annotated for 24 MHz, but the
  sensor ID, streaming and capture work at 19.2 MHz on this board.
- libcamera 0.7 warns about missing GC5035 rectangle controls and has no
  `gc5035.yaml` tuning file; capture works with the simple uncalibrated IPA.
- `gcti_bridge` is DMI-gated and intentionally board-scoped. Do not load it on
  unrelated systems unless testing with `force=1`.
- Kernel updates require a rebuild through DKMS (handled by `install.sh` or
  the `gcti-camera-dkms` `.deb`, provided kernel headers are installed).

## License and credits

GPL-2.0. See `LICENSE`.

`src/gc5035.c` is based on the GalaxyCore GC5035 driver from Intel's
`ipu6-drivers` project (copyright Bitland, Google and Intel; authors Liang
Wang, Hao He, Xingyu Wu and Tomasz Figa), modified to use mainline `INT3472`
resources and retain a legacy fallback.

`src/gcti_bridge.c` is based on the software-node graph construction approach
of the Linux kernel `drivers/media/pci/intel/ipu-bridge.c` (Dan Scally,
GPL-2.0). It uses the exported `ipu_bridge_parse_ssdb()` helper from the
in-tree `ipu-bridge` module.
