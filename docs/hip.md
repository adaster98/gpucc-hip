# Radeon RX 9070 XT measurements

The original SQLite tests used [ea9243d](https://github.com/adaster98/gpucc-hip/commit/ea9243d) on Linux x86-64 with a Radeon RX 9070 XT (gfx1201, Wave32, 16 GB), Ryzen 7 7800X3D, HIP 7.16.0, Clang 23.1.8 and GCC 16.2.1. Build with `make -j4 hip` and run `make test-hip`. All three suites passed, including tests for repeated GNU local labels, sparse array initializers and literal string comparisons. CUDA was not tested on this machine.

## Building the HIP compiler

The frontend and Arch D default to `-O1`. Main and Arch ABC use `-O2`. To build and test all four at `-O2`, run `make -B -j4 HIP_OPT=2 test-hip`. Restore the default with `make -B -j4 test-hip`. Use `-B` when switching because Make does not track flag changes. These flags optimize GPUCC itself and leave its x86 optimization settings unchanged.

On gfx1201 with LLVM 23.1.8, the Makefile disables two AMDGPU passes selectively. Disabling the load/store vectorizer avoids a compiler crash in `k_pp_expand_misses` and incorrect relocations in Arch D. Arch D also disables scalarization of global loads because the ELF emitter otherwise placed custom sections at offsets inconsistent with the allocated object size. The [HIP regression test](../tests/hip_decl_order.sh) exercises pointers across sections with different alignments.

With the same 1,506 SMP files and RAM-backed object output, the following medians cover 18 warm requests per build across four daemons each. Each daemon ran one untimed warmup. GPU time increased 1.6% with all units at `-O2`. Parsing and IR accounted for the largest slowdown.

| HIP build | Preprocessing | Declarations + sorting | Parsing + IR | GPU total |
|---|---:|---:|---:|---:|
| Default | 187.3 ms | 236.8 ms | 208.8 ms | 714.0 ms |
| All units at `-O2` | 186.2 ms | 238.6 ms | 223.7 ms | 725.4 ms |

In separate end-to-end tests at `-O2`, the median warm client took [89.15 ms for SQLite](hip-sqlite-o2.csv) and [0.704 s for UP and 1.012 s for SMP](hip-linux-o2.csv). SMP object writes varied from 86 to 267 ms. All 14 SQLite executables and all 14 kernel images matched the GCC checks described below, including the two-CPU checks on all seven SMP images. The following sections report the default build.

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

| Configuration | Main C files | Cold process | Warm client | Cold HIP stage | Warm HIP stage |
|---|---:|---:|---:|---:|---:|
| [SMP](linux-6.12.6-smp-defconfig), two CPUs | 1,506 | 1.457 s | 0.867 s | 1.694 s | 1.172 s |
| [UP](linux-6.12.6-up-defconfig), one CPU online | 1,093 | 1.257 s | 0.755 s | 1.482 s | 1.262 s |

Each value is the median of three runs with fresh output directories. The [raw timings](hip-linux.csv) include the separate daemon warmup. Process time covers compiling the main C list and writing objects, including client startup and IPC for warm runs. The HIP stage also compiles three vDSO sources in a fresh process, links and embeds the vDSO and checks its bytes. Both timers exclude reference preparation, the final kernel link, packaging and VM tests.

The previous **6.248 s** SMP median measured the cold HIP stage (5.821, 6.436 and 6.248 s). With those settings even a warm client took about 5 s. The build now caches up to 20 precompiled headers, reducing SMP token processing from 695.5 million to 103.2 million. Increasing the batch size from 256 to 312 files reduced SMP from six batches to five and UP from five to four. This cuts the number of times the declaration pass waits for the slowest file in a batch. On the RX 9070 XT, large kernel batches now use up to 768 macro expansion workers instead of 256. Identical code folding and parallel function splitting are enabled. The compiler clears temporary struct layout indices before reusing a header in another batch.

[Upstream's 0.567 s](benchmarks.md) measures a warm client compiling 1,648 SMP files in three batches on a 24 GiB RTX 3090. Its [demo](../demo/README.md) requires an external source list and configured kernel tree. The fork uses separate four-level paging configurations and a different host. These measurements compare build workflows and cannot isolate GPU hardware performance.

The HIP daemon records GPU cycles for the initial declaration pass of each file during warmup. It groups costly files together and fills the remaining slots with cheaper files to balance each batch. A change to the tracked inputs invalidates the order. Every request still compiles all files.

The three warm SMP requests took 0.779, 0.867 and 1.880 s. The last included 1.101 s of object writes. GPU time ranged from 728 to 744 ms.

The table gives stage times in milliseconds. Radeon entries are medians by stage, so they need not sum to the median total.

| Warm SMP | Preprocessing | Declarations + sorting | Parsing + IR | GPU total |
|---|---:|---:|---:|---:|
| RX 9070 XT | 194.0 | 245.9 | 213.3 | 733.9 |
| [Before declaration scheduling](https://github.com/adaster98/gpucc-hip/blob/7677d1b/docs/hip-linux.csv) | 225.4 | 347.5 | 207.2 | 859.8 |
| [RX 9070 XT before tuning](https://github.com/adaster98/gpucc-hip/blob/ac6f9a3/docs/hip-linux.csv) | 349.8 | 431.6 | 209.9 | 1,074.3 |
| RTX 3090 (upstream) | 119.7 | 174.8 | 169.1 | 514.8 |

All 14 benchmark images, including both warmups, matched the GCC reference in the SQLite guest test. All seven SMP images also matched the two-CPU device and networking checks. Two additional SMP images built with independently warmed daemons passed both tests. The [schedule regression test](../tests/hip_decl_order.sh) checks output names and header invalidation.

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

For warm timings, start a dedicated HIP daemon and reuse the same prepared tree. The first client request populates the cache. Use the three subsequent `core gpucc-client process` lines for the warm median.

```bash
export GPUCC_DAEMON_SOCK="$PWD/build/linux-$mode-$$.sock"
build/gpucc-hip --daemon --daemon-sock "$GPUCC_DAEMON_SOCK" &
pid=$!
for run in warmup 1 2 3; do
    python3 scripts/linux_hip.py "$k" "build/$mode-$run"
done
build/gpucc-client --daemon-stop --daemon-sock "$GPUCC_DAEMON_SOCK"
wait "$pid"
unset GPUCC_DAEMON_SOCK
```

Run one kernel daemon at a time on the 16 GiB card. For a separate diagnostic run, set `GPUCC_TRACE=1` on the build command. The message `[TRACE-DECL] Reusing measured order` confirms the daemon reused its schedule. Look for `TRACE-PP-SPLIT` to check macro expansion (Pass 2) and `Decl done` to check the initial declaration pass (3A). Tracing adds synchronization and changes the timings.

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
