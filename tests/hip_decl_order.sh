#!/bin/bash
# Exercise the learned order with duplicate basenames and a changed header.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
cd "$tmp"
sock=$tmp/daemon.sock
export GPUCC_DAEMON_BIN="$root/build/gpucc-hip"
trap '"$root/build/gpucc-client" --daemon-stop --daemon-sock "$sock"; rm -rf "$tmp"' EXIT
mkdir src
for i in {0..5}; do
    mkdir src/$i
    # Different section alignments expose incorrect ELF offsets in optimized HIP builds.
    cat >"src/$i/foo.c" <<EOF
#include "value.h"
static int value __attribute__((section(".values"))) = $i;
static int *ptr __attribute__((aligned(64), section(".refs"))) = &value;
int f$i(void) { return VALUE + *ptr; }
EOF
    echo "int f$i(void);" >>main.c
done
echo 'int main(void) { return f0()+f1()+f2()+f3()+f4()+f5() != 6*VALUE+15; }' >>main.c
for run in cold warm changed repeat; do
    case $run in
        cold) echo '#define VALUE 4' >src/value.h ;;
        changed) echo '#define VALUE 12' >src/value.h ;;
    esac
    mkdir "$run"
    GPUCC_TRACE=1 "$root/build/gpucc-client" --daemon-sock "$sock" --arch=D -mcmodel=kernel \
        --batch-size 2 -I"$tmp/src" --outdir "$tmp/$run" "$tmp"/src/*/foo.c >"$run.log" 2>&1
    if [[ $run == warm || $run == repeat ]]; then
        grep -q 'Reusing measured order' "$run.log"
    elif grep -q 'Reusing measured order' "$run.log"; then
        echo "Unexpected schedule reuse on $run" >&2
        exit 1
    fi
    for i in {0..5}; do
        nm "$run/000${i}_foo.o" | grep -q " T f$i$"
    done
    gcc -no-pie -include src/value.h main.c "$run"/*.o -o check
    ./check
done
