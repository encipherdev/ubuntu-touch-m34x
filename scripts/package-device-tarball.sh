#!/usr/bin/env bash
set -euo pipefail

# Packages compiled Halium kernel outputs + modules + overlay into a UBports device tarball
# matching halium-generic-adaptation-build-tools/build-tarball-mainline.sh (overlaystore + usrmerge)

WP="${WP:-$HOME/ut-m34x}"
KDIR="$WP/flop_s5e8825_kernel"
IMAGES_DIR="$KDIR/kernel_build/images_halium"
MOD_OUTDIR="$KDIR/modules_out"
PROJECT_DIR="/mnt/c/Users/geyming/.gemini/antigravity/scratch/ubuntu-touch-m34x"
OUT_DIR="${1:-$WP/out}"

mkdir -p "$OUT_DIR"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/partitions" "$TMP/system"

# 1. Partitions
cp -f "$IMAGES_DIR/boot_halium.img" "$TMP/partitions/boot.img"
cp -f "$IMAGES_DIR/vendor_boot_halium.img" "$TMP/partitions/vendor_boot.img"
if [ -f "$IMAGES_DIR/dtbo_m34x.img" ]; then
  cp -f "$IMAGES_DIR/dtbo_m34x.img" "$TMP/partitions/dtbo.img"
fi

# 2. Kernel modules (placed under /usr/lib/modules for usrmerge Ubuntu Touch 24.04)
if [ -d "$MOD_OUTDIR/lib/modules" ]; then
  mkdir -p "$TMP/system/usr/lib"
  cp -a "$MOD_OUTDIR/lib/modules" "$TMP/system/usr/lib/"
fi

# 3. Overlay files (overlaystore -> /opt/halium-overlay/)
if [ -d "$PROJECT_DIR/overlay/system" ]; then
  mkdir -p "$TMP/system/opt/halium-overlay"
  cp -a "$PROJECT_DIR/overlay/system/." "$TMP/system/opt/halium-overlay/"
fi

chmod 755 "$TMP/system"
if [ -d "$TMP/system/opt/halium-overlay/usr/lib/lxc-android-config" ]; then
  chmod 644 "$TMP/system/opt/halium-overlay/usr/lib/lxc-android-config/"* || true
fi

TAR_PATH="$OUT_DIR/device_m34x.tar.xz"
tar -cJf "$TAR_PATH" -C "$TMP" --owner=root --group=root partitions/ system/
date --utc '+%Y%m%d-%H%M%SZ' > "$OUT_DIR/device_m34x.tar.build"
ln -sf "device_m34x.tar.xz" "$OUT_DIR/device_m34x_usrmerge.tar.xz"
ln -sf "device_m34x.tar.build" "$OUT_DIR/device_m34x_usrmerge.tar.build"
[ -f "$KDIR/out/Module.symvers" ] && cp -f "$KDIR/out/Module.symvers" "$OUT_DIR/"

echo "Packaged UBports device tarball: $TAR_PATH"
ls -lh "$OUT_DIR"
