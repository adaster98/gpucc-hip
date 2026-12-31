#!/bin/bash
# Usage: bash tests/linux_hip.sh TREE STATIC_INIT STATIC_SQLITE GCC_BZIMAGE HIP_BZIMAGE
set -euo pipefail
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
awk 'BEGIN {
    print "CREATE TABLE t(id INTEGER PRIMARY KEY, k INTEGER, v TEXT);\nBEGIN;"
    for (i = 0; i < 10000; i++)
        printf "INSERT INTO t VALUES(%d,%d,%crow_%d%c);\n", i, i*37%1000, 39, i, 39
    print "COMMIT;\nSELECT COUNT(*), SUM(k), AVG(k) FROM t WHERE k > 250;"
    print "SELECT k, COUNT(*) FROM t GROUP BY k ORDER BY COUNT(*) DESC LIMIT 5;"
}' >"$tmp/input.sql"
cat >"$tmp/files" <<EOF
dir /dev 755 0 0
nod /dev/console 600 0 0 c 5 1
file /init $(realpath "$2") 755 0 0
file /sqlite $(realpath "$3") 755 0 0
file /input.sql $tmp/input.sql 644 0 0
EOF
"$1/scripts/gen_init_cpio" "$tmp/files" >"$tmp/init.cpio"
boot() {
    timeout 30 qemu-system-x86_64 -nodefaults -no-reboot -display none -serial stdio \
        -accel tcg -cpu max -m 512 -kernel "$1" -initrd "$tmp/init.cpio" \
        -append 'quiet console=ttyS0,115200 earlyprintk=serial rdinit=/init panic=1' | tee "$2"
    grep -q '^GPUCC_VM_BOOT_OK' "$2"
    grep -q '^7490|4681250|625.0' "$2"
    grep -q '^reboot: Restarting system' "$2"
    if grep -Eq 'BUG:|WARNING:|Oops:|panic|VM_FAIL' "$2"; then return 1; fi
}
boot "$4" "$tmp/gcc"
boot "$5" "$tmp/hip"
cmp "$tmp/gcc" "$tmp/hip"
