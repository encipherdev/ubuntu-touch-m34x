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
| `0008-apparmor-unix-peer-label-so-peersec.patch` | AppArmor | **Full enforce fix:** Implements `apparmor_unix_stream_connect` and `apparmor_socket_socketpair` LSM hooks in `security/apparmor/lsm.c` so `SK_CTX(sk)->peer` is populated for `SO_PEERSEC` (`GetConnectionCredentials` `LinuxSecurityLabel`), eliminating `-ENOPROTOOPT`. |

---

## 2. AppArmor Full `enforce` Mode

- **Kernel `SO_PEERSEC` Support (`0008-apparmor-unix-peer-label-so-peersec.patch`):**
  - Linux 5.10 mainline AppArmor implemented `apparmor_socket_getpeersec_stream` reading `SK_CTX(sk)->peer`, but never populated `ctx->peer` on `AF_UNIX` connections, returning `-ENOPROTOOPT`.
  - With `apparmor_unix_stream_connect` and `apparmor_socket_socketpair`, `org.freedesktop.DBus.GetConnectionCredentials` returns `LinuxSecurityLabel`, and stock `media-hub-server` and `biometryd` run natively without `"unconfined"` fallback shims.
- **DMA-BUF Heap & Camera Wrapper Rules (`overlay/usr/share/apparmor/hardware/graphics.d/apparmor-easyprof-ubuntu_m34x`):**
  - Android 12 `gralloc4` opens `/dev/dma_heap/system` instead of legacy `/dev/ion`, which caused confined Click apps to `SIGSEGV` in `enforce` mode when `EACCES` hit.
  - Adding `/dev/dma_heap/* rw`, `/dev/mali[0-9]* rw`, and the `cam_video_fix.so` / `lomiri-camera-app.bin` paths to `/usr/share/apparmor/hardware/graphics.d/apparmor-easyprof-ubuntu_m34x` allows all Click apps (including `Camera`) to run in full `enforce` mode.

---

## 3. Telephony (SMS & Call Audio)

- **Recurring SMS `INVALID_RESPONSE` / `E_INVALID_IPC`:**
  - Samsung `rild` (`libsec-ril-impl.so`) logs `Use default SMSC. ` (empty) and fails `IpcTxSendSms()` with `E_INVALID_IPC` until `ofono` queries/sets `ServiceCenterAddress`.
  - `overlay/m34x-cfg/m34x-call-audio.py` (`sync_smsc`) reads `ServiceCenterAddress` from `org.ofono.MessageManager` on `/ril_0` and `/ril_1`, calls `SetProperty("ServiceCenterAddress", sca)`, retries every 5s until synced, and re-syncs on `org.ofono.Modem` `PropertyChanged` (`Online`, `Interfaces`, `Powered`).
- **Incoming SMS & `sec_ril_shim` (`overlay/m34x-cfg/src/sec_ril_shim.c`):**
  - Stock Samsung `libsec-ril.so` logs `IpcRxIncomingMsg()` on incoming SMS, but does not forward `RIL_UNSOL_RESPONSE_NEW_SMS` to oFono unless `SecRil::SetEnableUnsolResponse(true)` is enabled.
  - Deploying `sec_ril_shim.c` as `/android/vendor/lib64/libsec-ril.so` (with stock `libsec-ril.so` renamed to `libsec-ril-impl.so` inside `/etc/systemd/system/m34x-cfg/vendor_lib64/`) dynamically resolves `secRilProxy` via `dlsym`, enables `SetEnableUnsolResponse(1)` on RIL requests, hooks `OnUnsolicitedResponse`, and normalizes `GET_SMSC_ADDRESS` (`"905598008000",145` -> `+905598008000`).
  - Must be linked against Bionic `liblog.so`, `libdl.so`, and `libc.so` (Android `linker64` requires explicit `DT_NEEDED` entries).
- **Display Boot Race (`lightdm` vs `composer@2.4`):**
  - If `lomiri-system-compositor` (`lightdm`) opens `/dev/dri/card0` before `android.hardware.graphics.composer@2.4-service` initializes, `composer@2.4` fails with `clearDisplay:: Failed to commit pset ret=-13` (`-EACCES`) and the screen stays frozen on the Samsung boot logo.
  - `overlay/m34x-cfg/systemd/10-wait-composer.conf` (`lightdm.service.d`) orders `lightdm` `After=lxc-android-config.service` and waits for `composer@2.4` before starting `lightdm`.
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
