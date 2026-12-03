#!/usr/bin/env bash
set -euo pipefail

# Post-flash USB RNDIS / Telnet bring-up diagnostics for Ubuntu Touch on M34 5G (m34x)

TARGET_SSH="${1:-phablet@10.15.19.82}"
TARGET_TELNET="${2:-192.168.2.15}"

echo "Checking SSH reachability on $TARGET_SSH..."
if ssh -o ConnectTimeout=3 -o StrictHostKeyChecking=no "$TARGET_SSH" "echo SSH_OK" 2>/dev/null; then
  echo "=== Connected via SSH! Collecting Halium diagnostics ==="
  ssh -o StrictHostKeyChecking=no "$TARGET_SSH" '
    echo "--- uname ---"; uname -a
    echo "--- AppArmor ---"; cat /sys/kernel/security/apparmor/profiles 2>/dev/null | head -n 10 || echo "AppArmor not mounted"
    echo "--- LXC android status ---"; sudo lxc-info -n android || true
    echo "--- Android mounts ---"; mount | grep -E "/android|/vendor|/userdata" || true
    echo "--- Loaded modules ---"; lsmod | head -n 30
    echo "--- dmesg errors ---"; dmesg | grep -iE "fail|error|panic|apparmor|exynos-drm|mcd-panel|goodix|scsc|ufs" | tail -n 40
  '
else
  echo "SSH not reachable at $TARGET_SSH. If stuck in initramfs panic shell, try:"
  echo "  telnet $TARGET_TELNET"
  echo "Inside telnet shell, inspect:"
  echo "  cat /proc/kmsg | tail -n 50"
  echo "  ls -la /dev/mapper /dev/disk/by-partlabel /lib/modules"
  echo "  cat /proc/mounts"
fi
