#!/usr/bin/env bash
set -euo pipefail

# Packages boot_halium.img, vendor_boot_halium.img, and (if present) dtbo_m34x.img
# into a Samsung Odin-flashable .tar archive using lz4 --content-size.

IMAGES_DIR="${1:?Usage: $0 <images_dir> <output_tar>}"
OUT_TAR="${2:?Usage: $0 <images_dir> <output_tar>}"

mkdir -p "$(dirname "$OUT_TAR")"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

lz4 -c -12 -B6 --content-size "$IMAGES_DIR/boot_halium.img" > "$TMP_DIR/boot.img.lz4"
lz4 -c -12 -B6 --content-size "$IMAGES_DIR/vendor_boot_halium.img" > "$TMP_DIR/vendor_boot.img.lz4"

FILES=("boot.img.lz4" "vendor_boot.img.lz4")
if [ -f "$IMAGES_DIR/dtbo_m34x.img" ]; then
  lz4 -c -12 -B6 --content-size "$IMAGES_DIR/dtbo_m34x.img" > "$TMP_DIR/dtbo.img.lz4"
  FILES+=("dtbo.img.lz4")
fi

tar -C "$TMP_DIR" -cf "$OUT_TAR" "${FILES[@]}"
echo "Created Odin package: $OUT_TAR"
