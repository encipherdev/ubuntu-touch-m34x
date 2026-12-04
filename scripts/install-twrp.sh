#!/usr/bin/env bash
set -euo pipefail

# Automated Ubuntu Touch 24.04-2.x (Halium 12) installer for Samsung Galaxy M34 5G (m34x) via TWRP.
# Prerequisites on host: adb, curl, tar, python3, debugfs (e2fsprogs), and an aarch64 C compiler
# (aarch64-linux-gnu-gcc or clang or zig).
# Prerequisites on device: Unlocked bootloader, vbmeta disabled, booted into TWRP recovery, stock Android 12 GRF vendor.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
WORK_DIR="${WORK_DIR:-$REPO_DIR/.install_work}"
DL_DIR="$WORK_DIR/downloads"
STAGE_DIR="$WORK_DIR/stage"

RELEASE_TAG="${RELEASE_TAG:-v1.0-enforce}"
RELEASE_BASE="https://github.com/encipherdev/ubuntu-touch-m34x/releases/download/${RELEASE_TAG}"
ROOTFS_URL="https://ci.ubports.com/job/ubuntu-touch-rootfs/job/ubports%252F24.04-2.x/lastSuccessfulBuild/artifact/ubuntu-touch-android9plus-rootfs-arm64.tar.gz"
HALIUM_URL="https://ci.ubports.com/job/UBportsCommunityPortsJenkinsCI/job/ubports%252Fporting%252Fcommunity-ports%252Fjenkins-ci%252Fgeneric_arm64/job/halium-12.0/lastSuccessfulBuild/artifact/halium_halium_arm64.tar.xz"
ROOTFS_SIZE_MB="${ROOTFS_SIZE_MB:-5120}"

for cmd in adb curl tar python3 debugfs; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "ERROR: Missing required tool: $cmd" >&2; exit 1; }
done

echo "=== [1/7] Checking TWRP device connection ==="
if ! adb get-state 2>/dev/null | grep -q recovery; then
  echo "ERROR: Device is not connected in TWRP recovery mode." >&2
  adb devices -l
  exit 1
fi

mkdir -p "$DL_DIR" "$STAGE_DIR/gnutar/bin" "$STAGE_DIR/gnutar/lib" "$WORK_DIR/bionic"

echo "=== [2/7] Downloading release boot images, UT rootfs, and Halium 12 image ==="
for img in boot_halium.img vendor_boot_halium.img dtbo_m34x.img; do
  if [ ! -f "$DL_DIR/$img" ]; then
    curl -fL -C - -o "$DL_DIR/$img" "$RELEASE_BASE/$img"
  fi
done
if [ ! -f "$DL_DIR/ut-rootfs.tar.gz" ]; then
  curl -fL -C - -o "$DL_DIR/ut-rootfs.tar.gz" "$ROOTFS_URL"
fi
if [ ! -f "$DL_DIR/halium_halium_arm64.tar.xz" ]; then
  curl -fL -C - -o "$DL_DIR/halium_halium_arm64.tar.xz" "$HALIUM_URL"
fi

echo "=== [3/7] Extracting android-rootfs.img and applying binary patches ==="
tar -xJf "$DL_DIR/halium_halium_arm64.tar.xz" -C "$WORK_DIR" system/var/lib/lxc/android/android-rootfs.img
ANDROID_IMG="$WORK_DIR/system/var/lib/lxc/android/android-rootfs.img"

debugfs -R "dump /system/lib64/libmedia_compat_layer.so $WORK_DIR/libmedia_compat_layer.so" "$ANDROID_IMG"
debugfs -R "dump /system/lib/libaudioclient.so $WORK_DIR/libaudioclient.so" "$ANDROID_IMG"
python3 "$REPO_DIR/scripts/patches/patch_media_compat.py" "$WORK_DIR/libmedia_compat_layer.so" "$WORK_DIR/libmedia_compat_layer.patched.so"
python3 "$REPO_DIR/scripts/patches/patch_audioclient.py" "$WORK_DIR/libaudioclient.so" "$WORK_DIR/libaudioclient.patched.so"

echo "=== [4/7] Extracting stock vendor RIL & Bionic stubs and compiling C shims ==="
adb shell "mkdir -p /mnt/v; mount -o ro /dev/block/mapper/vendor /mnt/v 2>/dev/null || true"
adb pull /mnt/v/lib64/libsec-ril.so "$WORK_DIR/libsec-ril-impl.so"
adb shell "umount /mnt/v 2>/dev/null || true"

debugfs -R "dump /apex/com.android.runtime/lib64/bionic/libc.so $WORK_DIR/bionic/libc.so" "$ANDROID_IMG" 2>/dev/null || \
  adb shell "mkdir -p /mnt/s; mount -o ro /dev/block/mapper/system /mnt/s 2>/dev/null || true" && \
  adb pull /mnt/s/apex/com.android.runtime/lib64/bionic/libc.so "$WORK_DIR/bionic/libc.so" 2>/dev/null || true
debugfs -R "dump /apex/com.android.runtime/lib64/bionic/libdl.so $WORK_DIR/bionic/libdl.so" "$ANDROID_IMG" 2>/dev/null || true
debugfs -R "dump /system/lib64/liblog.so $WORK_DIR/bionic/liblog.so" "$ANDROID_IMG" 2>/dev/null || true

if command -v aarch64-linux-gnu-gcc >/dev/null 2>&1; then
  aarch64-linux-gnu-gcc -shared -fPIC -O2 \
    "$REPO_DIR/overlay/m34x-cfg/src/cam_video_fix.c" -o "$WORK_DIR/libcam_video_fix.so" -ldl
  aarch64-linux-gnu-gcc -shared -fPIC -O2 -nostdlib -Wl,-soname,libsec-ril.so \
    "$REPO_DIR/overlay/m34x-cfg/src/sec_ril_shim.c" \
    "$WORK_DIR/bionic/liblog.so" "$WORK_DIR/bionic/libdl.so" "$WORK_DIR/bionic/libc.so" \
    -o "$WORK_DIR/libsec-ril.so"
elif command -v clang >/dev/null 2>&1; then
  clang --target=aarch64-linux-gnu -fuse-ld=lld -shared -fPIC -O2 \
    "$REPO_DIR/overlay/m34x-cfg/src/cam_video_fix.c" -o "$WORK_DIR/libcam_video_fix.so" -ldl
  clang --target=aarch64-linux-android31 -fuse-ld=lld -shared -fPIC -O2 -nostdlib -Wl,-soname,libsec-ril.so \
    "$REPO_DIR/overlay/m34x-cfg/src/sec_ril_shim.c" \
    "$WORK_DIR/bionic/liblog.so" "$WORK_DIR/bionic/libdl.so" "$WORK_DIR/bionic/libc.so" \
    -o "$WORK_DIR/libsec-ril.so"
else
  echo "ERROR: Install aarch64-linux-gnu-gcc or clang to compile C shims." >&2
  exit 1
fi

echo "=== [5/7] Staging GNU tar helper and m34x overlay ==="
tar -xzf "$DL_DIR/ut-rootfs.tar.gz" -C "$WORK_DIR/ut_tmp" \
  ./usr/bin/tar ./usr/bin/gzip \
  ./usr/lib/aarch64-linux-gnu/libacl.so.1* \
  ./usr/lib/aarch64-linux-gnu/libselinux.so.1 \
  ./usr/lib/aarch64-linux-gnu/libpcre2-8.so.0* \
  ./usr/lib/aarch64-linux-gnu/libc.so.6 \
  ./usr/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1 2>/dev/null || true
cp -a "$WORK_DIR/ut_tmp/usr/bin/tar" "$WORK_DIR/ut_tmp/usr/bin/gzip" "$STAGE_DIR/gnutar/bin/"
cp -a "$WORK_DIR/ut_tmp/usr/lib/aarch64-linux-gnu/"* "$STAGE_DIR/gnutar/lib/"
tar -cf "$WORK_DIR/gnutar.tar" -C "$STAGE_DIR/gnutar" .

OV="$STAGE_DIR/overlay"
rm -rf "$OV"
mkdir -p "$OV/etc/systemd/system/m34x-cfg/vendor_lib64" \
         "$OV/etc/systemd/system/usb-moded.service.d" \
         "$OV/etc/systemd/system/lxc-android-config.service.d" \
         "$OV/etc/systemd/system/apparmor.service.d" \
         "$OV/etc/systemd/system/lightdm.service.d" \
         "$OV/etc/systemd/system/multi-user.target.wants" \
         "$OV/etc/system-image/config.d"

cp -a "$REPO_DIR/overlay/system/." "$OV/"
cp -a "$REPO_DIR/overlay/usr" "$OV/"
cp -a "$REPO_DIR/overlay/m34x-cfg/NetworkManager.conf" \
      "$REPO_DIR/overlay/m34x-cfg/halium.yaml" \
      "$REPO_DIR/overlay/m34x-cfg/init-abox-alsa.sh" \
      "$REPO_DIR/overlay/m34x-cfg/lomiri-camera-app-wrap" \
      "$REPO_DIR/overlay/m34x-cfg/m34x-call-audio.py" \
      "$REPO_DIR/overlay/m34x-cfg/m34x-early-setup.sh" \
      "$REPO_DIR/overlay/m34x-cfg/ofono" \
      "$REPO_DIR/overlay/m34x-cfg/touch-alsa.pa" \
      "$OV/etc/systemd/system/m34x-cfg/"
cp -f "$WORK_DIR/libcam_video_fix.so" "$OV/etc/systemd/system/m34x-cfg/"
ln -sf libcam_video_fix.so "$OV/etc/systemd/system/m34x-cfg/cam_video_fix.so"
cp -f "$WORK_DIR/libmedia_compat_layer.patched.so" "$OV/etc/systemd/system/m34x-cfg/libmedia_compat_layer.so"
cp -f "$WORK_DIR/libaudioclient.patched.so" "$OV/etc/systemd/system/m34x-cfg/libaudioclient.so"
cp -f "$WORK_DIR/libsec-ril-impl.so" "$OV/etc/systemd/system/m34x-cfg/vendor_lib64/libsec-ril-impl.so"
cp -f "$WORK_DIR/libsec-ril.so" "$OV/etc/systemd/system/m34x-cfg/vendor_lib64/libsec-ril.so"

cp -f "$REPO_DIR/overlay/m34x-cfg/systemd/"*.service \
      "$REPO_DIR/overlay/m34x-cfg/systemd/"*.rc \
      "$OV/etc/systemd/system/"
cp -f "$REPO_DIR/overlay/m34x-cfg/systemd/10-m34x-args.conf" "$OV/etc/systemd/system/usb-moded.service.d/"
cp -f "$REPO_DIR/overlay/m34x-cfg/systemd/10-m34x-vndbinder.conf" "$OV/etc/systemd/system/lxc-android-config.service.d/"
cp -f "$REPO_DIR/overlay/m34x-cfg/systemd/lxc-android-config.conf" "$OV/etc/systemd/system/apparmor.service.d/"
cp -f "$REPO_DIR/overlay/m34x-cfg/systemd/10-wait-composer.conf" "$OV/etc/systemd/system/lightdm.service.d/"

for svc in m34x-early-setup.service m34x-call-audio.service m34x-abox-mixer.service m34x-android-audio-hal.service; do
  ln -sf "../$svc" "$OV/etc/systemd/system/multi-user.target.wants/$svc"
done

printf '[service]\nbase: system-image.ubports.com\nhttp_port: 80\nhttps_port: 443\nchannel: 24.04-2.x/arm64/android9plus/daily\ndevice: m34x\n' > "$OV/etc/system-image/channel.ini"
ln -sf ../client.ini "$OV/etc/system-image/config.d/00_default.ini"
ln -sf ../channel.ini "$OV/etc/system-image/config.d/01_channel.ini"

chmod 755 "$OV/etc/systemd/system/m34x-cfg/"*.sh "$OV/etc/systemd/system/m34x-cfg/"*.py \
          "$OV/etc/systemd/system/m34x-cfg/lomiri-camera-app-wrap" "$OV/etc/systemd/system/m34x-cfg/"*.so
tar -cf "$WORK_DIR/overlay.tar" --owner=0 --group=0 -C "$OV" .

echo "=== [6/7] Formatting userdata (ext4), creating ${ROOTFS_SIZE_MB}MB rootfs.img, and extracting on device ==="
adb push "$WORK_DIR/gnutar.tar" /tmp/gnutar.tar
adb shell "
set -e
umount /mnt/ut_root /mnt/ut_data /data 2>/dev/null || true
mke2fs -t ext4 -F /dev/block/by-name/userdata
mkdir -p /mnt/ut_data /mnt/ut_root /tmp/gnutar
mount -t ext4 /dev/block/by-name/userdata /mnt/ut_data
truncate -s ${ROOTFS_SIZE_MB}M /mnt/ut_data/rootfs.img
mke2fs -t ext4 -F /mnt/ut_data/rootfs.img
mount -o loop /mnt/ut_data/rootfs.img /mnt/ut_root
tar -xf /tmp/gnutar.tar -C /tmp/gnutar
"
adb push "$DL_DIR/ut-rootfs.tar.gz" /mnt/ut_data/ut-rootfs.tar.gz
adb push "$ANDROID_IMG" /mnt/ut_data/android-rootfs.img
adb push "$WORK_DIR/overlay.tar" /tmp/overlay.tar
adb shell '
set -e
/tmp/gnutar/lib/ld-linux-aarch64.so.1 --library-path /tmp/gnutar/lib /tmp/gnutar/bin/gzip -dc /mnt/ut_data/ut-rootfs.tar.gz | \
  /tmp/gnutar/lib/ld-linux-aarch64.so.1 --library-path /tmp/gnutar/lib /tmp/gnutar/bin/tar --numeric-owner --xattrs --xattrs-include="*" -xpf - -C /mnt/ut_root
rm -f /mnt/ut_data/ut-rootfs.tar.gz
mkdir -p /mnt/ut_root/var/lib/lxc/android
mv /mnt/ut_data/android-rootfs.img /mnt/ut_root/var/lib/lxc/android/android-rootfs.img
chmod 644 /mnt/ut_root/var/lib/lxc/android/android-rootfs.img
/tmp/gnutar/lib/ld-linux-aarch64.so.1 --library-path /tmp/gnutar/lib /tmp/gnutar/bin/tar --keep-directory-symlink --numeric-owner -xpf /tmp/overlay.tar -C /mnt/ut_root
cp -a /mnt/ut_root/usr/share/click/preinstalled/camera.ubports/4.2.1/lomiri-camera-app /mnt/ut_root/etc/systemd/system/m34x-cfg/lomiri-camera-app.bin
chmod 755 /mnt/ut_root/etc/systemd/system/m34x-cfg/lomiri-camera-app.bin
sync
umount /mnt/ut_root
e2fsck -fy /mnt/ut_data/rootfs.img
umount /mnt/ut_data
'

echo "=== [7/7] Flashing boot_halium.img, vendor_boot_halium.img, and dtbo_m34x.img ==="
adb push "$DL_DIR/boot_halium.img" /tmp/boot_halium.img
adb push "$DL_DIR/vendor_boot_halium.img" /tmp/vendor_boot_halium.img
adb push "$DL_DIR/dtbo_m34x.img" /tmp/dtbo_m34x.img
adb shell '
set -e
dd if=/tmp/boot_halium.img of=/dev/block/by-name/boot bs=4096 conv=fsync
dd if=/tmp/vendor_boot_halium.img of=/dev/block/by-name/vendor_boot bs=4096 conv=fsync
dd if=/tmp/dtbo_m34x.img of=/dev/block/by-name/dtbo bs=4096 conv=fsync
sync
rm -f /tmp/boot_halium.img /tmp/vendor_boot_halium.img /tmp/dtbo_m34x.img /tmp/overlay.tar /tmp/gnutar.tar
'
echo "Installation complete! Run 'adb reboot' to boot Ubuntu Touch."
