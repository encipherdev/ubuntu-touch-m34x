#!/bin/sh
# Early boot configuration & bind-mounts for Samsung Galaxy M34 5G (m34x)

bind_if_needed() {
    src="$1"
    dst="$2"
    if [ -e "$src" ] && [ -e "$dst" ] && ! mountpoint -q "$dst"; then
        mount --bind "$src" "$dst"
    fi
}

CFG="/etc/systemd/system/m34x-cfg"

bind_if_needed "$CFG/NetworkManager.conf" /etc/NetworkManager/NetworkManager.conf
bind_if_needed "$CFG/halium.yaml" /etc/deviceinfo/devices/halium.yaml
bind_if_needed "$CFG/ofono" /etc/ofono
bind_if_needed "$CFG/touch-alsa.pa" /etc/pulse/touch.pa

# Android compat / Halium camera video fixes
bind_if_needed "$CFG/libmedia_compat_layer.so" /android/system/lib64/libmedia_compat_layer.so
bind_if_needed "$CFG/libaudioclient.so" /android/system/lib/libaudioclient.so
bind_if_needed "$CFG/lomiri-camera-app-wrap" /usr/share/click/preinstalled/camera.ubports/4.2.1/lomiri-camera-app

# Bind Exynos FIMC-IS camera sensor modules if not yet bound
for d in /sys/devices/platform/is_sensor_*; do
    [ -e "$d/driver" ] || basename "$d" > /sys/bus/platform/drivers/FIMC-IS-SENSOR-MODULE/bind 2>/dev/null || true
done

# Camera flash & fingerprint device permissions
chmod 0666 /sys/class/camera/flash/rear_flash 2>/dev/null || true
chown 1000:1000 /dev/esfp0 2>/dev/null || true
chmod 0666 /dev/esfp0 2>/dev/null || true

# Allocate Waydroid binderfs nodes (anbox-binder, anbox-hwbinder, anbox-vndbinder)
if [ -e /dev/binderfs/binder-control ]; then
    python3 - << 'PY' 2>/dev/null || true
import fcntl, os, struct
BINDER_CTL_ADD = (3 << 30) | (264 << 16) | (ord('b') << 8) | 1  # _IOWR('b', 1, 264)
with open('/dev/binderfs/binder-control', 'rb') as f:
    for name in ('anbox-binder', 'anbox-hwbinder', 'anbox-vndbinder'):
        if not os.path.exists('/dev/binderfs/' + name):
            try:
                fcntl.ioctl(f.fileno(), BINDER_CTL_ADD, struct.pack('256sII', name.encode(), 0, 0))
            except FileExistsError:
                pass
        if os.path.exists('/dev/binderfs/' + name) and not os.path.exists('/dev/' + name):
            os.symlink('/dev/binderfs/' + name, '/dev/' + name)
            os.chmod('/dev/binderfs/' + name, 0o666)
for hname in ('binder', 'hwbinder', 'vndbinder'):
    if os.path.exists('/dev/binderfs/' + hname) and not os.path.exists('/dev/' + hname):
        os.symlink('/dev/binderfs/' + hname, '/dev/' + hname)
PY
fi

