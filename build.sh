#!/bin/bash
set -xe

export PLATFORM_VERSION=12
export ANDROID_MAJOR_VERSION=s
export TARGET_SOC=s5e8825
export SKIP_FIPS_CRYPTO_INTEGRITY=1
export SKIP_EXYNOS_FMP_INTEGRITY=1

[ -d build ] || git clone https://gitlab.com/ubports/community-ports/halium-generic-adaptation-build-tools build
./build/build.sh "$@"
