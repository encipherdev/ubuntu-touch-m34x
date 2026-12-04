# Installation & Build Guide (`m34x`)

## 1. Prerequisites

- **Device:** Samsung Galaxy M34 5G (`SM-M346B2`) with **unlocked bootloader** and **stock Android 12 GRF `vendor`** (do **not** replace `vendor` with Android 16/17 custom ROM vendor, as `hwc3` lacks HIDL `composer@2.4` required by Halium 12).
- **vbmeta:** Flash `vbmeta_disabled.img` (disables AVB verification).
- **Recovery:** TWRP for `m34x` (used to format `userdata` as `ext4`, populate `/data/rootfs.img`, and flash `boot_halium.img`, `vendor_boot_halium.img`, `dtbo_m34x.img`).
- **Host Environment:** Linux or WSL2 (Ubuntu) with `clang`/`lld` (`LLVM=1`) or `aarch64-linux-gnu-gcc`, `git`, `python3`, `debugfs` (`e2fsprogs`), `mkbootimg`, `adb`, `curl`, and `tar`/`xz`.

---

## 1.5 Quick Automated Install (TWRP)

If you have the device connected in TWRP recovery, you can run the automated installer which downloads `v1.0-enforce` boot images, Ubuntu Touch `24.04-2.x` rootfs, and Halium 12 `android-rootfs.img`, compiles shims, applies binary patches & overlay, formats `userdata` as `ext4`, builds `/data/rootfs.img`, and flashes `boot`, `vendor_boot`, and `dtbo`:

```bash
chmod +x scripts/install-twrp.sh
./scripts/install-twrp.sh
adb reboot
```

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
# 1. Camera video mode shim (blocks /dev/video* probing + preserves tpidr_el0+40)
aarch64-linux-gnu-gcc -shared -fPIC -O2 \
  overlay/m34x-cfg/src/cam_video_fix.c -o libcam_video_fix.so -ldl

# 2. Samsung RIL shim (must link Bionic liblog.so, libdl.so, libc.so for Android linker64)
aarch64-linux-gnu-gcc -shared -fPIC -O2 -nostdlib -Wl,-soname,libsec-ril.so \
  overlay/m34x-cfg/src/sec_ril_shim.c \
  /path/to/bionic/liblog.so /path/to/bionic/libdl.so /path/to/bionic/libc.so \
  -o libsec-ril.so
```

### 4.2 Generate the Binary Patches

Pull the target binaries from `android-rootfs.img` (or live device) and run the reproducible patch scripts in `scripts/patches/`:

```bash
# 1. 64-bit libmedia_compat_layer.so (MediaRecorder::readAudio false stack check)
adb pull /android/system/lib64/libmedia_compat_layer.so /tmp/libmedia_compat_layer.so
python3 scripts/patches/patch_media_compat.py /tmp/libmedia_compat_layer.so /tmp/libmedia_compat_layer.patched.so

# 2. 32-bit libaudioclient.so (AudioSystem::releaseAudioSessionId no-op)
adb pull /android/system/lib/libaudioclient.so /tmp/libaudioclient.so
python3 scripts/patches/patch_audioclient.py /tmp/libaudioclient.so /tmp/libaudioclient.patched.so
```

### 4.3 Install Overlay Files on Device

1. Copy `overlay/system/*` and `overlay/usr/*` into `/` (preserving `usrmerge` `/lib -> usr/lib` symlinks with `tar --keep-directory-symlink`).
2. Copy `overlay/m34x-cfg/*`, `libcam_video_fix.so` (plus symlink `cam_video_fix.so -> libcam_video_fix.so`), and the 2 patched binaries into `/etc/systemd/system/m34x-cfg/`.
3. Set up the RIL overlay in `/etc/systemd/system/m34x-cfg/vendor_lib64/`:
   - Copy stock `/vendor/lib64/libsec-ril.so` to `vendor_lib64/libsec-ril-impl.so`.
   - Copy the compiled `sec_ril_shim.c` output to `vendor_lib64/libsec-ril.so`.
4. Copy `/usr/share/click/preinstalled/camera.ubports/4.2.1/lomiri-camera-app` to `/etc/systemd/system/m34x-cfg/lomiri-camera-app.bin`.
5. Install systemd units, `.rc` overrides, and drop-ins:
   - `/etc/systemd/system/`: `m34x-early-setup.service`, `m34x-call-audio.service`, `m34x-abox-mixer.service`, `m34x-android-audio-hal.service`, `m34x-android-nfc-hal.service`, `m34x-vndservicemanager.rc`, `m34x-disabled-tee.rc`, `m34x-disabled-vk.rc`
   - `/etc/systemd/system/usb-moded.service.d/10-m34x-args.conf`
   - `/etc/systemd/system/lxc-android-config.service.d/10-m34x-vndbinder.conf`
   - `/etc/systemd/system/apparmor.service.d/lxc-android-config.conf`
   - `/etc/systemd/system/lightdm.service.d/10-wait-composer.conf`
6. Enable the services and reboot:
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl enable m34x-early-setup.service \
     m34x-call-audio.service m34x-abox-mixer.service m34x-android-audio-hal.service
   sudo reboot
   ```
