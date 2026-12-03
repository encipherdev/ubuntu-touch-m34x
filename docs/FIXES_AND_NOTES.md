# Technical Fixes & Porting Notes (`m34x`)

This document records every root cause discovered and fixed during the bring-up of Ubuntu Touch `24.04-2.x` (Halium 12) on the Samsung Galaxy M34 5G (`s5e8825`).

---

## 1. Kernel Patches (`kernel/patches/`)

| Patch | Subsystem | Root Cause & Fix |
| :--- | :--- | :--- |
| `0001-fs-notify-fix-fanotify_fdinfo-signature.patch` | `fs/notify` | Fixes `fanotify_fdinfo` function signature mismatch when `CONFIG_FANOTIFY` + AppArmor/Halium configs are enabled. |
| `0002-apparmor-fix-SK_CTX-for-inline-sk_security.patch` | AppArmor | Fixes `SK_CTX` pointer/inline `sk_security` handling in the 5.10 AppArmor backport. |
| `0003-watchdog-s3c2410-disable-boot-watchdog-for-halium.patch` | Watchdog | Prevents `s3c2410_wdt` from resetting the device during Halium early boot before userspace kicks it. |
| `0004-media-exynos-camera-guard-null-vender-private-data.patch` | Exynos Camera | Guards `NULL` `vender_private_data` dereferences in `fimc-is` / `pablo` camera driver paths. |
| `0005-gpu-arm-mali-use-task-tgid-for-pid-lookup.patch` | Mali GPU | Uses `task_tgid` for PID lookup in `mali_kbase` so multi-threaded Wayland/Mir clients resolve memory/context properly. |
| `0006-media-exynos-camera-defer-probe-until-camera-dma-heap.patch` | Exynos Camera | Defers camera probe until `samsung_dma_heap` registers `"camera"` heap. |
| `0007-media-exynos-camera-defer-iommu-group-until-dma-heap.patch` | Exynos Camera | **Critical camera fix:** `pablo-device-iommu-group.c` probed before `samsung_dma_heap` registered `"camera"`/`"system"`, leaving `dh_camera`/`dh_system` `NULL` and causing `-ENOMEM (-12)` in `is_subdev_internal_alloc_buffer` (`VIDIOC_S_INPUT`). Defers with `-EPROBE_DEFER` until `dma_heap_find("camera")` & `dma_heap_find("system")` succeed. |

---

## 2. AppArmor & Userspace Crashes

- **Click Apps Segfaulting on Launch:**
  - The 5.10 kernel lacks `SO_PEERSEC` AppArmor socket mediation (`ENOPROTOOPT`), causing confined Click apps to crash on launch.
  - `m34x-apparmor-complain.service` runs `After=apparmor.service click-apparmor.service` (`WantedBy=multi-user.target`) and switches `/var/lib/apparmor/profiles/click_*` to complain mode (`/sbin/apparmor_parser -Cr`).
- **`media-hub-server` `SIGABRT` (`Camera` / Media Playback Crash):**
  - `org.freedesktop.DBus.GetConnectionCredentials` omits `LinuxSecurityLabel` without `SO_PEERSEC`, causing `media-hub-server` to throw `std::runtime_error("apparmor::Context cannot be created for empty name.")`.
  - `scripts/patches/patch_media_hub.py` patches `0x33610` to fall back to `"unconfined"`, loaded via `~/.config/systemd/user/media-hub.service.d/m34x.conf`.
- **`biometryd` `boost::optional` Crash:**
  - `biometryd` crashed when `GetConnectionAppArmorSecurityContext` failed.
  - `overlay/m34x-cfg/src/biometry_aa_fix.c` (`LD_PRELOAD` via `biometryd-m34x.conf`) returns `"unconfined"` on `AppArmorSecurityContextUnknown`.

---

## 3. Telephony (SMS & Call Audio)

- **Recurring SMS `INVALID_RESPONSE` / `E_INVALID_IPC`:**
  - Samsung `rild` (`libsec-ril-impl.so`) logs `Use default SMSC. ` (empty) and fails `IpcTxSendSms()` with `E_INVALID_IPC` until `ofono` queries/sets `ServiceCenterAddress`.
  - `overlay/m34x-cfg/m34x-call-audio.py` (`sync_smsc`) reads `ServiceCenterAddress` from `org.ofono.MessageManager` on `/ril_0` and `/ril_1`, calls `SetProperty("ServiceCenterAddress", sca)`, retries every 5s until synced, and re-syncs on `org.ofono.Modem` `PropertyChanged` (`Online`, `Interfaces`, `Powered`).
- **Voice Call Audio:**
  - `m34x-call-audio.py` listens to `org.ofono.VoiceCallManager` `CallAdded`/`CallRemoved`, suspends PulseAudio, configures ABOX ALSA mixer, and activates HIDL `secaudiohalaidl` (`cpcall`) via `libgbinder`.

---

## 4. Camera (Photo & Video Recording)

- **Sensor Binding & Flash Permissions:**
  - `is_sensor_jn1@2D`, `is_sensor_4ha@5A`, and `is_sensor_hi1339@20` did not auto-bind to `FIMC-IS-SENSOR-MODULE` at boot. `m34x-early-setup.sh` binds any unbound `/sys/devices/platform/is_sensor_*` and sets `0666` on `/sys/class/camera/flash/rear_flash`.
- **Video Mode & Recording (3 Root Causes Fixed):**
  1. **`/dev/video*` Device Scanning Killed Active `3AA0` Stream:** When `lomiri-camera-app` started video recording, a userspace thread opened/closed every `/dev/video*` node including `/dev/video110` (`exynos-is-30s`), triggering `is_ischain_group_stop` on `3AA0` and crashing the active stream with `DICO_3AA_SystemConfig: timeout` / `SHOT_NDONE [E10]`. `cam_video_fix.c` intercepts `open`/`open64`/`openat`/`openat64` for `/dev/video*` inside the app process (`EACCES`), while `c2.exynos.h264.encoder` (`PID 150`) still accesses `/dev/video7` (`s5p-mfc-enc`) normally.
  2. **False `-fstack-protector` Abort Across Hybris Callback:** In `AudioCapture::run()`, `android::MediaRecorder::readAudio()` (Bionic `libmedia_compat_layer.so`) calls into glibc `AudioCapture::recorderReadAudioCallback`. Because `tpidr_el0` points to glibc's TCB (where `+40` is mutable across `QThread::start()`), Bionic's stack canary check aborted. Fixed in both `cam_video_fix.c` (saves/restores `[tpidr_el0 + 40]` around the callback, using `dlopen("libmedia.so.1", RTLD_LAZY)` fallback) and `patch_media_compat.py` (nops `0x33040` in `libmedia_compat_layer.so` for its callers).
  3. **`camera_service` Deadlock on `media.audio_flinger`:** Halium does not run `audioserver`. When `StagefrightRecorder` tore down `AudioRecord`, `~AudioRecord()` called `AudioSystem::releaseAudioSessionId()` -> `get_audio_flinger()`, looping forever in `ServiceManager::getService("media.audio_flinger")` while holding `AudioSystem::gLock`. `patch_audioclient.py` patches `AudioSystem::releaseAudioSessionId()` in 32-bit `libaudioclient.so` to return immediately (`bx lr`).

---

## 5. Wi-Fi & Networking

- `overlay/m34x-cfg/NetworkManager.conf` sets `wifi.scan-rand-mac-address=no` and marks `wifi-aware0;wlan1;p2p0` unmanaged.
- Ubuntu Touch `24.04` stores NetworkManager profiles via Netplan in `/etc/netplan/90-NM-*.yaml` (generated into `/run/NetworkManager/system-connections/`), where `psk=` is persisted.

---

## 6. Waydroid (`binderfs` Node Allocation)

- On Halium (`vendor_type != MAINLINE`), Waydroid's `setupBinderNodes()` skips `probeBinderDriver()` and requires `/dev/anbox-binder`, `/dev/anbox-hwbinder`, and `/dev/anbox-vndbinder` (separate from Halium's `/dev/binder`, `/dev/hwbinder`, `/dev/vndbinder`).
- Because the kernel has `CONFIG_ANDROID_BINDERFS=y`, `overlay/m34x-cfg/m34x-early-setup.sh` allocates `anbox-binder`, `anbox-hwbinder`, and `anbox-vndbinder` via `BINDER_CTL_ADD` on `/dev/binderfs/binder-control` and symlinks them into `/dev/`.

---

## 6. Debugging Tips for Next Developer / AI

- **Android `logcat` from `adb shell`:** `lxc-attach` fails under `sudo` (`Failed to rexec as memfd`). Use `nsenter`:
  ```bash
  RILD_PID=$(pgrep -f rild | head -n1)
  sudo nsenter -t "$RILD_PID" -m -u -i -n -p /system/bin/logcat -d
  ```
- **Remaining Fingerprint Investigation (`ec6xx`):**
  - `/dev/esfp0` permissions are set (`1000:1000`, `0666`), and `biometryd` talks to `vendor.samsung.hardware.biometrics.fingerprint@3.0-service`.
  - Next step: investigate why `bauth_FPBAuthService` returns `check_opcode func_ret_val error = 53` (`Do not update calib!`) and why `ec6xx_drdy` IRQ does not fire in `/proc/interrupts` (`drivers/fingerprint/ec6xx-spi.c`).
