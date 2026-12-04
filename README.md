# Ubuntu Touch (Halium 12) for Samsung Galaxy M34 5G (`m34x`)

Clean, reproducible Halium 12 / Ubuntu Touch `24.04-2.x` device port for the **Samsung Galaxy M34 5G** (`SM-M346B2`, `s5e8825` / Exynos 1280).

> **Note:** This repository contains kernel patches, Halium/device configs, systemd units, small C shims, and binary patchers — **not** prebuilt `.img` blobs or bloated stock dumps.

---

## Device Specifications

| Property | Value |
| :--- | :--- |
| **Model** | Samsung Galaxy M34 5G (`SM-M346B2`) |
| **Codename** | `m34x` |
| **SoC** | Samsung Exynos 1280 (`s5e8825`) |
| **Kernel** | Linux `5.10.274` (FloppyKernel base + Halium 12 patches) |
| **Halium / Android Base** | Halium 12 (Android 12 vendor/system container) |
| **Ubuntu Touch** | `24.04-2.x` (Noble, Lomiri / Mir) |

---

## Port Status

### Working
- **Display & GPU:** Mir / Lomiri compositor, hardware accelerated rendering (ARM Mali + `0005-gpu-arm-mali-use-task-tgid-for-pid-lookup.patch`).
- **Touchscreen & Buttons:** Full touch input, power/volume keys.
- **Wi-Fi & Mobile Data:** `wlan0` (`slsi` driver, `wifi.scan-rand-mac-address=no`), `ofono` + `rild` data.
- **Telephony (Calls & SMS):**
  - Voice calls with HIDL `secaudiohalaidl` + ABOX ALSA routing (`m34x-call-audio.py`).
  - SMS send/receive (`sync_smsc` in `m34x-call-audio.py` syncs `ServiceCenterAddress` on boot and modem state changes so `rild` never hits empty-SMSC `E_INVALID_IPC`).
- **Audio & Media:** PulseAudio + ABOX ALSA mixer (`init-abox-alsa.sh`), stock `media-hub-server` with native kernel `SO_PEERSEC`.
- **Camera (Photo & Video):**
  - Rear & front sensors (`jn1`, `4ha`, `hi1339`), flash (`/sys/class/camera/flash/rear_flash`), photo capture & gallery save.
  - Video preview & H.264/AAC MP4 recording (`c2.exynos.h264.encoder` via `/dev/video7` + PulseAudio `/dev/socket/micshm`).
- **AppArmor (`enforce`) & Click Apps:** Full AppArmor `enforce` mode with native `SO_PEERSEC` (`0008-apparmor-unix-peer-label-so-peersec.patch`) and `/dev/dma_heap/*` GPU rules (`apparmor-easyprof-ubuntu_m34x`); all Click apps (`Clock`, `Calendar`, `Weather`, `Notes`, `Camera`, `OpenStore`, `Terminal`) run confined in `enforce` mode.
- **Waydroid:** Preinstalled Waydroid `1.6.3` (`LineageOS 20` / `HALIUM_12`) runs cleanly using `binderfs` nodes (`anbox-binder`, `anbox-hwbinder`, `anbox-vndbinder`) allocated by `m34x-early-setup.sh`.
- **USB / ADB / MTP:** ADB shell and USB networking (`usb0` tethering).

### Partial / Experimental
- **NFC:** `m34x-android-nfc-hal.service` present; untested end-to-end.
- **Vibration:** `[VIB] timeout, off` occasionally logged in `dmesg`; basic haptics present.

### Not Working / Open Issues
- **Fingerprint Sensor (`ec6xx` / `/dev/esfp0`):**
  - `biometryd` connects to `vendor.samsung.hardware.biometrics.fingerprint@3.0-service` natively with kernel `SO_PEERSEC`.
  - However, `bauth_FPBAuthService` returns `check_opcode func_ret_val error = 53` (`Do not update calib!`) and no `ec6xx_drdy` IRQ fires in `/proc/interrupts`.
- **GNSS / GPS:** `vendor.samsung.hardware.gnss@2.1-service` logs `Error creating IO port` / `disconnected` in `logcat`.
- **Samsung TEE / Proca / VaultKeeper:** `PA_DAEMON` / `CASS_DEBUG` / `gatekeeper@1.0` fail inside the LXC container (`TA_PKG: model name does not match`).

---

## Repository Layout

```text
.
├── deviceinfo                  # Halium deviceinfo (partitions, cmdline, sizes)
├── manifests/m34x.xml          # Repo manifest for Halium/kernel sources
├── kernel/
│   ├── halium.config           # Kernel config fragment for Halium 12
│   └── patches/                # 0001..0007 minimal kernel patches
├── halium/                     # Halium initrd helpers
├── overlay/
│   ├── m34x-cfg/               # Device-specific systemd units, shims & scripts
│   │   ├── src/                # C sources (biometry_aa_fix.c, cam_video_fix.c, sec_ril_shim.c)
│   │   ├── systemd/            # Systemd services, user overrides & Android rc overrides
│   │   ├── m34x-early-setup.sh # Boot-time bind-mounts & sysfs permissions
│   │   ├── m34x-call-audio.py  # oFono CP-call audio router & SMSC sync daemon
│   │   └── ...
│   └── system/                 # Rootfs overlay files (udev rules, deviceinfo, session env)
├── scripts/
│   ├── build-halium-kernel.sh  # Kernel + boot_halium.img / vendor_boot_halium.img builder
│   ├── patches/                # Reproducible binary patchers (media-hub, media_compat, audioclient)
│   └── ...
└── docs/
    ├── INSTALL.md              # Step-by-step build, flash & overlay setup guide
    └── FIXES_AND_NOTES.md      # Technical deep-dive of every fix for devs & AI
```

---

## Documentation

- **[Installation & Build Guide](docs/INSTALL.md)** — How to build the kernel, flash `boot_halium.img` / `vendor_boot_halium.img`, and deploy the overlay.
- **[Technical Fixes & Porting Notes](docs/FIXES_AND_NOTES.md)** — Root causes and exact fixes for every subsystem (essential reading for continuing this port).
