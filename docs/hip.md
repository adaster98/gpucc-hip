# Radeon RX 9070 XT measurements

Tested [ea9243d](https://github.com/adaster98/gpucc-hip/commit/ea9243d) on Linux x86-64 with a Radeon RX 9070 XT (gfx1201, Wave32, 16 GB), Ryzen 7 7800X3D, HIP 7.16.0, Clang 23.1.8 and GCC 16.2.1. Build with `make -j4 hip` and run `make test-hip`. All three suites passed, including tests for repeated GNU local labels, sparse array initializers and literal string comparisons. CUDA was not tested on this machine.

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

## Linux 7.4

The [single-CPU x86-64 configuration](linux-7.4-defconfig) uses Linux 7.4 from kernel.org. The measurement set contains 617 C sources matching members of vmlinux.a, lib/lib.a and arch/x86/lib/lib.a. Kbuild supplies the remaining assembly, generated files, tools and packaging.

**GPUCC emitted all 617 objects in one invocation.** The full link still failed on unresolved references in nine objects, including scheduler helpers, retpoline and CFI section boundaries, and memory-management helpers. The verified mixed build used [46 GCC objects](linux-7.4-gcc.txt), including 37 kept on GCC during boot testing. The list records the tested configuration. Individual failures have not been demonstrated for all 37.

| Compilation of the same 571 C files | Time |
|---|---:|
| GCC with Kbuild flags, -Os, 16 workers, one run | 14.95 s |
| GPUCC cold compiler wall, one run | 2.05 s |
| GPUCC warm client process, three runs | 2.42, 2.32, 1.87 s |
| GPUCC warm GPU stages, three runs | 1.67, 1.68, 1.71 s |

These times exclude the 46 GCC fallback objects, linking, objtool and packaging. The upstream Linux 6.12.6 benchmark uses a different kernel, configuration and file set.

The HIP build used Arch D with 48 files per batch and the [demo kernel flags](../demo/common.sh) plus the kernel's lib/crypto/x86 include directory. The HIP kernel code model now defaults to one precompiled header. Multiple headers caused boot failures in testing. The single-header default is a workaround. Set `GPUCC_NO_PCH=1` to diagnose header reuse or `GPUCC_MAX_PCHS` to override the limit.

Each warm build booted under QEMU 10.0.13 with KVM and 512 MiB RAM. A static init launched the HIP-built SQLite shell and requested a reboot after the query finished. The output matched the GCC reference VM, including the aggregate below. Configurations with 598 or 599 GPUCC objects showed faults or timeouts and are excluded.

```text
VM_KERNEL 7.4.0 x86_64
7490|4681250|625.0
999|10
998|10
997|10
996|10
995|10
GPUCC_VM_BOOT_OK
reboot: Restarting system
```
