#!/usr/bin/env bash
set -euo pipefail

# Patches Halium dynparts initrd.img-touch-arm64 for Samsung Galaxy M34 5G (s5e8825):
# 1. Support /dev/mapper/<label> dynamic partitions (vendor, vendor_dlkm, product, odm, system_ext)
#    when mount_android_partitions() reads fstab.s5e8825.
# 2. Ensure depmod runs before modprobe -a in load_kernel_modules() so kmod works
#    with vendor_boot dlkm modules, and continue safely if optional sibling-device modules fail.

IN_INITRD="${1:?Usage: $0 <input-initrd.img> <output-initrd.img>}"
OUT_INITRD="${2:?Usage: $0 <input-initrd.img> <output-initrd.img>}"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cd "$TMP_DIR"
gzip -dc "$IN_INITRD" | cpio -idmu 2>/dev/null

python3 - <<'PYEOF'
from pathlib import Path

p = Path("scripts/halium")
txt = p.read_text()

# 1. Add /dev/mapper lookup in mount_android_partitions()
old_lookup = '''\t\t# In case fstab provides /dev/mmcblk0p* lines
\t\tpath="/dev/$label"
\t\tfor dir in by-partlabel by-name by-label by-path by-uuid by-partuuid by-id; do'''

new_lookup = '''\t\t# In case fstab provides /dev/mmcblk0p* lines or dynamic partitions (/dev/mapper)
\t\tpath="/dev/$label"
\t\tif [ -e "/dev/mapper/$label$ab_slot_suffix" ]; then
\t\t\tpath="/dev/mapper/$label$ab_slot_suffix"
\t\telif [ -e "/dev/mapper/$label" ]; then
\t\t\tpath="/dev/mapper/$label"
\t\telse
\t\tfor dir in by-partlabel by-name by-label by-path by-uuid by-partuuid by-id; do'''

assert old_lookup in txt, "Could not find mount_android_partitions lookup block"
txt = txt.replace(old_lookup, new_lookup, 1)

old_done = '''\t\t\telif [ -e "/dev/disk/$dir/$label" ]; then
\t\t\t\tpath="/dev/disk/$dir/$label"
\t\t\t\tbreak
\t\t\tfi
\t\tdone'''

new_done = '''\t\t\telif [ -e "/dev/disk/$dir/$label" ]; then
\t\t\t\tpath="/dev/disk/$dir/$label"
\t\t\t\tbreak
\t\t\tfi
\t\tdone
\t\tfi'''

assert old_done in txt, "Could not find end of disk lookup loop"
txt = txt.replace(old_done, new_done, 1)

# 2. Ensure depmod -a runs and modprobe does not abort on sibling modules
old_load = '''load_kernel_modules() {
\tmkdir -p /lib/modules
\tcd /lib/modules
\tln -sf /lib/modules "/lib/modules/$(uname -r)"

\ttell_kmsg "Loading kernel modules from $(pwd)"

\tcat modules.load | while read line; do
\t\tset -- $line
\t\t# Skip commented entries
\t\t[ "$1" = "#" ] && continue
\t\tmodprobe -a "$1"
\tdone

\tcd -
}'''

new_load = '''load_kernel_modules() {
\tmkdir -p /lib/modules /lib/firmware
\tif [ -d /vendor/firmware ]; then
\t\tfor fw in /vendor/firmware/*; do
\t\t\t[ -e "$fw" ] && ln -sf "$fw" /lib/firmware/ 2>/dev/null || true
\t\tdone
\tfi
\tif [ -w /sys/module/firmware_class/parameters/path ]; then
\t\techo -n /vendor/firmware > /sys/module/firmware_class/parameters/path || true
\tfi
\tcd /lib/modules
\tln -sf /lib/modules "/lib/modules/$(uname -r)"

\tif [ ! -f modules.load ]; then
\t\ttell_kmsg "No /lib/modules/modules.load found, skipping"
\t\tcd -
\t\treturn 0
\tfi

\tif [ ! -f modules.dep.bin ] && command -v depmod >/dev/null 2>&1; then
\t\ttell_kmsg "Generating modules.dep.bin via depmod"
\t\tdepmod -a || true
\tfi

\ttell_kmsg "Loading kernel modules from $(pwd)"

\tcat modules.load | tr -d '\\r' | while read line; do
\t\tset -- $line
\t\t# Skip commented entries
\t\t[ -z "$1" ] && continue
\t\t[ "$1" = "#" ] && continue
\t\tmodname="${1%.ko}"
\t\tmodname="${modname##*/}"
\t\tmodprobe -a "$modname" || tell_kmsg "modprobe warning for $1"
\tdone

\tcd -
}'''

assert old_load in txt, "Could not find load_kernel_modules block"
txt = txt.replace(old_load, new_load, 1)

# 3. Fallback to /fstab.s5e8825 from vendor_boot when generic Halium GSI has no device fstab
old_mount_android = '\t\tmount_android_partitions "${rootmnt}/var/lib/lxc/android/rootfs/fstab*" ${rootmnt}/android ${rootmnt}/userdata'
new_mount_android = '''\t\tif ls ${rootmnt}/var/lib/lxc/android/rootfs/fstab* >/dev/null 2>&1; then
\t\t\tmount_android_partitions "${rootmnt}/var/lib/lxc/android/rootfs/fstab*" ${rootmnt}/android ${rootmnt}/userdata
\t\telif [ -f /fstab.s5e8825 ]; then
\t\t\tmount_android_partitions "/fstab.s5e8825" ${rootmnt}/android ${rootmnt}/userdata
\t\tfi'''
assert old_mount_android in txt, "Could not find mount_android_partitions call"
txt = txt.replace(old_mount_android, new_mount_android, 1)

# 3b. Single-rootfs.img images embed android-rootfs.img inside /halium-system/var/lib/lxc/android/
# instead of a separate /tmpmnt/android-rootfs.img on userdata; check for the file directly.
old_android_img_branch = '''\tif [ $file_layout = "halium" ]; then
\t\t# rootfs.img and Android system.img are separate
\t\ttell_kmsg "mounting android system image from userdata partition"
\t\tmount -o loop,$MOUNT "/tmpmnt/$ANDROID_IMAGE" $MOUNT_LOCATION'''
new_android_img_branch = '''\tif [ -f "/tmpmnt/$ANDROID_IMAGE" ]; then
\t\t# rootfs.img and Android system.img are separate
\t\ttell_kmsg "mounting android system image from userdata partition"
\t\tmount -o loop,$MOUNT "/tmpmnt/$ANDROID_IMAGE" $MOUNT_LOCATION'''
assert old_android_img_branch in txt, "Could not find android image branch"
txt = txt.replace(old_android_img_branch, new_android_img_branch, 1)

p.write_text(txt)
print("Successfully patched scripts/halium")

# 3c. Patch /init so klibc run-init and systemd work when bootloader passes write-only console=ram (dss-1)
init_p = Path("init")
itxt = init_p.read_text()
old_validate = '''validate_init() {
\trun-init -n "${rootmnt}" "${1}"
}'''
new_validate = '''# Samsung sboot passes console=ram (dss-1 write-only), which makes open(/dev/console) return ENODEV.
# Bind tty0 to console if /dev/console cannot be opened for read/write.
if ! sh -c "exec <${rootmnt}/dev/console >/dev/null 2>&1" 2>/dev/null; then
\tif [ -e "${rootmnt}/dev/tty0" ]; then
\t\tmount --bind "${rootmnt}/dev/tty0" "${rootmnt}/dev/console" 2>/dev/null || true
\tfi
fi
mkdir -p /dev
if [ -e "${rootmnt}/dev/console" ] && ! sh -c "exec </dev/console >/dev/null 2>&1" 2>/dev/null; then
\t[ -e /dev/console ] || cp -a "${rootmnt}/dev/console" /dev/console 2>/dev/null || true
\tmount --bind "${rootmnt}/dev/console" /dev/console 2>/dev/null || true
fi

validate_init() {
\trun-init -n "${rootmnt}" "${1}"
}'''
assert old_validate in itxt, "Could not find validate_init in /init"
itxt = itxt.replace(old_validate, new_validate, 1)
init_p.write_text(itxt)
print("Successfully patched /init console fallback")

# 4. Guard Qualcomm-specific rndis_bam.rndis in scripts/panic/telnet on Exynos configfs
t = Path("scripts/panic/telnet")
ttxt = t.read_text()
old_bam_mkdir = '        mkdir $GADGET_DIR/g1/functions/rndis_bam.rndis'
new_bam_mkdir = '        mkdir $GADGET_DIR/g1/functions/rndis_bam.rndis 2>/dev/null || true'
old_bam_ln = '        ln -s $GADGET_DIR/g1/functions/rndis_bam.rndis $GADGET_DIR/g1/configs/c.1'
new_bam_ln = '        [ -d $GADGET_DIR/g1/functions/rndis_bam.rndis ] && ln -s $GADGET_DIR/g1/functions/rndis_bam.rndis $GADGET_DIR/g1/configs/c.1'
if old_bam_mkdir in ttxt:
    ttxt = ttxt.replace(old_bam_mkdir, new_bam_mkdir, 1)
if old_bam_ln in ttxt:
    ttxt = ttxt.replace(old_bam_ln, new_bam_ln, 1)
t.write_text(ttxt)
print("Successfully patched scripts/panic/telnet")
PYEOF

mkdir -p dev
if [ "$(id -u)" -eq 0 ]; then
  [ -e dev/console ] || mknod -m 600 dev/console c 5 1
  [ -e dev/null ] || mknod -m 666 dev/null c 1 3
fi

if command -v lz4 >/dev/null 2>&1; then
  find . | cpio --quiet -o -H newc -R root:root | lz4 -9cl > "$OUT_INITRD"
  echo "Patched Halium initrd (LZ4) written to: $OUT_INITRD"
else
  find . | cpio --quiet -o -H newc -R root:root | gzip -9 > "$OUT_INITRD"
  echo "Patched Halium initrd (gzip) written to: $OUT_INITRD"
fi
