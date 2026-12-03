# Installation & Build Guide (`m34x`)

## 1. Prerequisites

- **Device:** Samsung Galaxy M34 5G (`SM-M346B2`) with **unlocked bootloader**.
- **vbmeta:** Flash `vbmeta_disabled.img` (disables AVB verification).
- **Recovery:** TWRP for `m34x` (used to flash `boot_halium.img`, `vendor_boot_halium.img`, and rootfs).
- **Host Environment:** Linux or WSL2 (Ubuntu) with `clang`/`lld` (`LLVM=1`), `git`, `python3`, `mkbootimg`, `adb`, and `tar`/`xz`.

---

## 2. Building the Halium Kernel & Boot Images

1. Clone the `s5e8825` kernel source (FloppyKernel `5.10.274`) into your workspace and apply all patches in `kernel/patches/` in order:
   ```bash
   git am /path/to/ubuntu-touch-m34x/kernel/patches/*.patch
   ```
2. Run the build script (configure paths inside `scripts/build-halium-kernel.sh` if needed):
   ```bash
   ./scripts/build-halium-kernel.sh
   ```
   Key build flags used for `s5e8825`:
   - `TARGET_SOC=s5e8825`
   - `LLVM=1 LLVM_IAS=1`
   - `SKIP_EXYNOS_FMP_INTEGRITY=1`
   - Applies `kernel/halium.config` fragment on top of the stock `m34x` defconfig.
3. The script produces:
   - `out/boot_halium.img`
   - `out/vendor_boot_halium.img`

---

## 3. Flashing Images (TWRP)

1. Boot the device into TWRP.
2. Push and flash the Halium boot images:
   ```bash
   adb push out/boot_halium.img /tmp/
   adb push out/vendor_boot_halium.img /tmp/
   adb shell dd if=/tmp/boot_halium.img of=/dev/block/by-name/boot
   adb shell dd if=/tmp/vendor_boot_halium.img of=/dev/block/by-name/vendor_boot
   ```
3. Install the Ubuntu Touch `24.04-2.x` Halium 12 rootfs + `android` system/vendor images (via Halium/UT rootfs installer or `scripts/build-ubuntu-touch-rootfs.sh`).

---

## 4. Building & Deploying the Device Overlay (`overlay/m34x-cfg`)

### 4.1 Compile the C Shims (on device or with `aarch64` clang/gcc)

```bash
# 1. biometryd AppArmor fallback shim
clang --target=aarch64-linux-gnu -fuse-ld=lld -shared -fPIC -O2 -nostdlib \
  -Wl,--unresolved-symbols=ignore-all \
  overlay/m34x-cfg/src/biometry_aa_fix.c -o libbiometry_aa_fix.so

# 2. Camera video mode shim (blocks /dev/video* probing + preserves tpidr_el0+40)
clang --target=aarch64-linux-gnu -fuse-ld=lld -shared -fPIC -O2 -nostdlib \
  -Wl,--unresolved-symbols=ignore-all \
  overlay/m34x-cfg/src/cam_video_fix.c -o libcam_video_fix.so

# 3. Samsung RIL shim (if needed for legacy RIL audio/hooks)
clang --target=aarch64-linux-gnu -fuse-ld=lld -shared -fPIC -O2 \
  overlay/m34x-cfg/src/sec_ril_shim.c -o libsec-ril-shim.so -ldl
```

### 4.2 Generate the Binary Patches

Pull the target binaries from the live device and run the reproducible patch scripts in `scripts/patches/`:

```bash
# 1. media-hub-server (AppArmor empty label fallback)
adb pull /usr/bin/media-hub-server /tmp/media-hub-server
python3 scripts/patches/patch_media_hub.py /tmp/media-hub-server /tmp/media-hub-server-m34x

# 2. 64-bit libmedia_compat_layer.so (MediaRecorder::readAudio false stack check)
adb pull /android/system/lib64/libmedia_compat_layer.so /tmp/libmedia_compat_layer.so
python3 scripts/patches/patch_media_compat.py /tmp/libmedia_compat_layer.so /tmp/libmedia_compat_layer.patched.so

# 3. 32-bit libaudioclient.so (AudioSystem::releaseAudioSessionId no-op)
adb pull /android/system/lib/libaudioclient.so /tmp/libaudioclient.so
python3 scripts/patches/patch_audioclient.py /tmp/libaudioclient.so /tmp/libaudioclient.patched.so
```

### 4.3 Install Overlay Files on Device

1. Copy `overlay/system/*` into `/`.
2. Copy `overlay/m34x-cfg/*`, the compiled `.so` shims, and the 3 patched binaries into `/etc/systemd/system/m34x-cfg/`.
3. Copy `/usr/share/click/preinstalled/camera.ubports/4.2.1/lomiri-camera-app` to `/etc/systemd/system/m34x-cfg/lomiri-camera-app.bin`.
4. Install systemd units & drop-ins:
   - `/etc/systemd/system/`: `m34x-early-setup.service`, `m34x-apparmor-complain.service`, `m34x-call-audio.service`, `m34x-abox-mixer.service`, `m34x-android-audio-hal.service`, `m34x-android-nfc-hal.service`
   - `/etc/systemd/system/biometryd.service.d/m34x.conf` (`biometryd-m34x.conf`)
   - `/home/phablet/.config/systemd/user/media-hub.service.d/m34x.conf` (`media-hub-m34x.conf`)
5. Enable the services and reboot:
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl enable m34x-early-setup.service m34x-apparmor-complain.service \
     m34x-call-audio.service m34x-abox-mixer.service m34x-android-audio-hal.service
   sudo reboot
   ```
