#!/usr/bin/env bash
set -euo pipefail

WORKDIR="${HOME}/ut-m34x"
WIN_PROJECT="/mnt/c/Users/geyming/.gemini/antigravity/scratch/ubuntu-touch-m34x"

echo "[1/5] Checking RAM and swap inside WSL2..."
free -h

echo "[2/5] Installing kernel build dependencies..."
sudo apt-get update
sudo apt-get install -y \
  git bc bison build-essential ccache curl flex \
  libncurses-dev libssl-dev libelf-dev python3 python3-pip \
  lz4 cpio device-tree-compiler dwarves zip unzip rsync

echo "[3/5] Preparing workspace at ${WORKDIR} (native ext4 for fast/case-sensitive builds)..."
mkdir -p "${WORKDIR}"
cd "${WORKDIR}"

if [ ! -d "flop_s5e8825_kernel" ]; then
  git clone --depth=1 -b floppy-new https://github.com/FlopKernel-Series/flop_s5e8825_kernel.git
fi

echo "[4/5] Copying halium.config fragment into kernel tree..."
cp -f "${WIN_PROJECT}/kernel/halium.config" "${WORKDIR}/flop_s5e8825_kernel/arch/arm64/configs/halium.config"

echo "[5/5] Next step: integrate halium.config into kernel_build/scripts/build.sh and test defconfig merge."
echo "Note: On 8 GB host RAM, limit build jobs (e.g. -j2 or -j3) to prevent OOM during ThinLTO."
