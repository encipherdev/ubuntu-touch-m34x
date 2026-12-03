#!/usr/bin/env bash
set -euo pipefail

# Builds flashable Ubuntu Touch 24.04 rootfs.img from device_m34x.tar.xz + Halium generic rootfs.
# Run inside WSL2 as root (e.g.: wsl -d Ubuntu -u root ...) because system-image-from-ota.sh uses losetup/mount.
# Usage: ./build-ubuntu-touch-rootfs.sh [halium_version: 13|14|16] [home_dir]

HALIUM_VER="${1:-13}"
BASE_HOME="${2:-/home/geyming}"
WP="${WP:-$BASE_HOME/ut-m34x}"
PROJECT_DIR="/mnt/c/Users/geyming/.gemini/antigravity/scratch/ubuntu-touch-m34x"
TOOLS_DIR="$WP/halium/ubports-build-tools"
WORK_DIR="$WP/rootfs_work"
OUT_DIR="$WP/out"
DEVICE_TARBALL="$OUT_DIR/device_m34x.tar.xz"

if [ ! -f "$DEVICE_TARBALL" ]; then
  echo "ERROR: $DEVICE_TARBALL not found. Run package-device-tarball.sh first."
  exit 1
fi

mkdir -p "$WORK_DIR/ota" "$OUT_DIR"
cd "$WORK_DIR"
cp -f "$PROJECT_DIR/deviceinfo" "$WORK_DIR/deviceinfo"
sed -i "s/^deviceinfo_halium_version=.*/deviceinfo_halium_version=\"${HALIUM_VER}\"/" "$WORK_DIR/deviceinfo"

ln -sf "$TOOLS_DIR" "$WORK_DIR/build"
rm -f "$WORK_DIR/ota/ubuntu_command" "$WORK_DIR/ota/rootfs.tar.xz" "$WORK_DIR/ota/version.tar.xz"
"$TOOLS_DIR/prepare-fake-ota.sh" "$DEVICE_TARBALL" "$WORK_DIR/ota"
"$TOOLS_DIR/system-image-from-ota.sh" "$WORK_DIR/ota/ubuntu_command" "$OUT_DIR"

echo "Flashable rootfs images built in $OUT_DIR:"
ls -lh "$OUT_DIR"
