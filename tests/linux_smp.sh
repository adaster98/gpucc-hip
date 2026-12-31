#!/bin/bash
# Usage: bash tests/linux_smp.sh TREE STATIC_BUSYBOX GCC_BZIMAGE HIP_BZIMAGE
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

cat >"$tmp/init" <<'INIT'
#!/bin/sh
set -e
export PATH=/bin
/bin/busybox --install -s /bin
mount -t proc proc /proc
mount -t sysfs sys /sys
mount -t devtmpfs dev /dev
test "$(cat /sys/devices/system/cpu/online)" = 0-1
test "$(nproc)" = 2
echo "CPUs online $(cat /sys/devices/system/cpu/online)"
echo "PCI $(ls /sys/bus/pci/devices | wc -l) VirtIO $(ls /sys/bus/virtio/devices | wc -l)"
ip link show eth0 >/dev/null
ip link show eth1 >/dev/null
ip link set lo up
ping -c 2 127.0.0.1 >/dev/null
echo NET_PING_OK
mount -t tmpfs tmpfs /tmp
printf abc >/tmp/test
sha256sum /tmp/test
for fs in tmpfs devtmpfs ext4 ext2 vfat iso9660 overlay squashfs fuse; do
    grep -qw "$fs" /proc/filesystems
done
echo "Crypto drivers $(grep -c '^name' /proc/crypto)"
for group in cpu cpuacct blkio devices freezer pids; do
    grep -qw "$group" /proc/cgroups
done
echo GPUCC_VM_BOOT_OK
reboot -f
INIT
cat >"$tmp/list" <<EOF
dir /bin 755 0 0
dir /dev 755 0 0
dir /sys 755 0 0
dir /proc 755 0 0
dir /tmp 755 0 0
nod /dev/console 600 0 0 c 5 1
file /bin/busybox $(realpath "$2") 755 0 0
slink /bin/sh busybox 777 0 0
file /init $tmp/init 755 0 0
EOF
"$1/usr/gen_init_cpio" "$tmp/list" >"$tmp/init.cpio"
boot() {
    timeout 60 qemu-system-x86_64 -no-reboot -display none -serial stdio -accel tcg \
        -cpu max -m 512 -smp 2 -kernel "$1" -initrd "$tmp/init.cpio" \
        -nic user,model=e1000 -netdev user,id=n0 -device virtio-net-pci,netdev=n0 \
        -device virtio-rng-pci -append 'quiet console=ttyS0,115200 rdinit=/init panic=1' | tee "$2"
    grep -q '^PCI 8 VirtIO 2' "$2"
    grep -q '^Crypto drivers 40' "$2"
    grep -q '^GPUCC_VM_BOOT_OK' "$2"
    grep -q '^reboot: Restarting system' "$2"
    if grep -Eq 'BUG:|WARNING:|Oops:|panic' "$2"; then return 1; fi
}
boot "$3" "$tmp/gcc"
boot "$4" "$tmp/hip"
cmp "$tmp/gcc" "$tmp/hip"
