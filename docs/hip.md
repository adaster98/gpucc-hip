# Radeon RX 9070 XT measurements

The original SQLite tests used [ea9243d](https://github.com/adaster98/gpucc-hip/commit/ea9243d) on Linux x86-64 with a Radeon RX 9070 XT (gfx1201, Wave32, 16 GB), Ryzen 7 7800X3D, HIP 7.16.0, Clang 23.1.8 and GCC 16.2.1. Build with `make -j4 hip` and run `make test-hip`. All three suites passed, including tests for repeated GNU local labels, sparse array initializers and literal string comparisons. CUDA was not tested on this machine.

## SQLite 3.47.2

| Compile time | Radeon best | Radeon median | [Upstream RTX 3090](https://github.com/kklemon/gpucc/blob/15c7fcf/docs/benchmarks.md) |
|---|---:|---:|---:|
| Cold process | 240.10 ms | 245.09 ms | 212 ms |
| Warm client process | 88.16 ms | 88.89 ms | 62.8 ms |
| Warm GPU stages | 86.47 ms | 87.23 ms | 57.8 ms |
| Warm parsing and IR | 19.87 ms | 20.09 ms | 16.7 ms |

[Raw timings](hip-sqlite.csv) cover three fresh processes, one daemon warmup and ten timed client requests. Process timing includes startup, IPC where applicable, and writing objects. Linking is excluded. The original CUDA measurements used a different host and toolchain.

The earlier HIP revision d3bfaaa took 119.95 ms median warm, including 51.24 ms for parsing and IR. Reducing the HIP parser worker limit from 20 to 12 per reported compute unit and limiting dedicated heavy jobs to eight brought median end-to-end time down 26%. The local GCC -O0 baseline compiled the same two files in parallel in 2.35 s median.

### Workload and verification

Use the [3.47.2 amalgamation](https://www.sqlite.org/2024/sqlite-amalgamation-3470200.zip) with the following arguments to either the compiler or the client. For the client, start `build/gpucc-hip --daemon --daemon-sock /tmp/gpucc-hip.sock` and use `build/gpucc-client --daemon-sock /tmp/gpucc-hip.sock` in a second terminal.

```bash
d=$PWD/sqlite-amalgamation-3470200
mkdir -p sqlout
printf '%s\n' "$d/sqlite3.c" "$d/shell.c" > sql-files.txt
build/gpucc-hip --arch=D --profile --batch-size 96 --outdir sqlout \
    -I"$d" -D_GNU_SOURCE -DSQLITE_THREADSAFE=1 -DSQLITE_OMIT_LOAD_EXTENSION @sql-files.txt
gcc sqlout/sqlite3.o sqlout/shell.o -lm -lpthread -ldl -o sqlite-hip
```

All 14 executables matched GCC byte for byte on 10,107 lines of query output. The workload extends the [10,000-row upstream test](../scripts/bench_runtime.py) with the following SQL.

```sql
CREATE INDEX by_k ON t(k);
SELECT id,k,v,row_number() OVER (PARTITION BY k ORDER BY id) FROM t ORDER BY id;
SELECT t.id,sum(b.k) FROM t JOIN t b ON t.k=b.k WHERE t.id<100 GROUP BY t.id ORDER BY t.id;
PRAGMA integrity_check;
```

## Linux 6.12.6 on the RX 9070 XT

Both x86-64 configurations booted from the [unmodified kernel.org release](https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.12.6.tar.xz). Neither vmlinux link used GCC C objects. The [previous Linux 7.4 experiment](https://github.com/adaster98/gpucc-hip/tree/e6cb871) required a source patch and remains available in Git history.

| Configuration | HIP C objects for vmlinux | Additional vDSO C inputs | HIP stage, seconds |
|---|---:|---:|---:|
| [SMP](linux-6.12.6-smp-defconfig), two CPUs in QEMU | 1,506 | 3 | 5.821, 6.436, 6.248 |
| [UP](linux-6.12.6-up-defconfig), one CPU online | 1,093 | 3 | 4.368 |

The [upstream demo](../demo/README.md) depends on a preconfigured tree and a file list outside the repository. These configurations reproduce the published boot checks. The source counts differ from upstream's 1,648 and 695, so the timings cannot be compared directly.

The timer covers two fresh compiler processes, linking and embedding the vDSO, and checking its bytes. It excludes reference preparation, final kernel linking, packaging and VM tests. The script uses Arch D with 48 files per batch. It disables PCH reuse, identical code folding and parallel splitting within functions. Splitting could leave a reference to `convert_to_fxsr` in a configuration without IA32 emulation. Both configs use four-level paging. The five-level build faulted during early boot.

The [build script](../scripts/linux_hip.py) classifies each archive member by its C or assembly source and rejects unknown or ambiguous inputs. It adds the final timestamp object and rebuilds the embedded vDSO from three C files plus Kbuild assembly. Kbuild supplies generated inputs, host tools, standalone assembly, the 16-bit setup and the decompressor. GPUCC still uses its host assembler for complex inline assembly. The script extracts the kernel from bzImage and compares it byte for byte with the stripped HIP-linked ELF. Binaries can differ between builds.

### Reproduce the kernel build

Use a fresh disposable source tree for each configuration. Run these commands from the fork root. The script writes generated files and build products in the tree. Save the GCC reference first. These small test configurations disable CPU mitigations and are intended for QEMU only.

```bash
make -j4 hip
make test-hip
k=/path/to/linux-6.12.6
mode=smp  # or up
cp "docs/linux-6.12.6-$mode-defconfig" "$k/.config"
make -C "$k" olddefconfig
make -C "$k" -j14 'CC=gcc -std=gnu11' bzImage
cp "$k/arch/x86/boot/bzImage" "build/$mode-gcc.bzImage"
python3 scripts/linux_hip.py "$k" "build/$mode-hip"
```

GCC 16 needs the explicit C dialect for the decompressor. Subsequent HIP runs can reuse the prepared tree with a fresh output directory. Each output includes the source lists, link map, unstripped ELF, vmlinux and bzImage. Resolve guest faults with `addr2line -fe build/smp-hip/vmlinux.unstripped ADDRESS`.

### Compare with the GCC reference

The [SMP test](../tests/linux_smp.sh) uses QEMU 10.2.3 with TCG, two vCPUs, 512 MiB and a static BusyBox (tested with Debian 1.37). It checks both CPUs are online, eight PCI devices, two VirtIO devices, two Ethernet interfaces, loopback ping, a tmpfs file checksum, filesystem availability, 40 crypto drivers, six cgroup controllers and reboot. It compares serial output against GCC.

```bash
bash tests/linux_smp.sh "$k" /path/to/static/busybox build/smp-gcc.bzImage build/smp-hip/bzImage
```

The [SQLite test](../tests/linux_hip.sh) works with either configuration. Use the HIP SQLite objects from the earlier recipe. Both guests run the same static userspace. The 10,000-row query returned `7490|4681250|625.0` followed by five grouped counts and the serial output matched GCC byte for byte. The test machine used generic x86-64 Debian glibc 2.41 and libgcc 14 static libraries because its native runtime used AVX-512 instructions unavailable under TCG.

```bash
gcc -static -march=x86-64 tests/linux_init.c -o build/linux-init
gcc -static sqlout/sqlite3.o sqlout/shell.o -lm -lpthread -ldl -o build/sqlite-static
bash tests/linux_hip.sh "$k" build/linux-init build/sqlite-static \
    "build/$mode-gcc.bzImage" "build/$mode-hip/bzImage"
```
