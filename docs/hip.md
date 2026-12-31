# Radeon RX 9070 XT measurements

The original SQLite and mixed-kernel tests used [ea9243d](https://github.com/adaster98/gpucc-hip/commit/ea9243d) on Linux x86-64 with a Radeon RX 9070 XT (gfx1201, Wave32, 16 GB), Ryzen 7 7800X3D, HIP 7.16.0, Clang 23.1.8 and GCC 16.2.1. Build with `make -j4 hip` and run `make test-hip`. All three suites passed, including tests for repeated GNU local labels, sparse array initializers and literal string comparisons. CUDA was not tested on this machine.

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

## Linux 7.4 on the RX 9070 XT

The [single-CPU x86-64 configuration](linux-7.4-defconfig) booted with **zero GCC C objects in the vmlinux link**. The [build script](../scripts/linux_hip.py) uses three HIP invocations with Arch D, 48 files per batch, precompiled headers and identical code folding disabled. The all-files PCH build faulted during driver initialization.

| HIP inputs | Count |
|---|---:|
| Ordinary C members of vmlinux.a, lib/lib.a and arch/x86/lib/lib.a, deduplicated | 617 |
| Position-independent startup objects, gdt_idt and map_kernel | 2 |
| Final version timestamp and generated export metadata | 2 |
| Additional C files compiled into the embedded vDSO | 3 |

Kbuild prepares a reference tree, including assembly, headers, linker scripts and generated metadata. The HIP link uses only assembly members from the original archives. The script checks for unexpected members, rejects absolute startup relocations, verifies the embedded vDSO bytes and compares the extracted bzImage payload with the stripped HIP-linked ELF. Host tools still assemble, link and package the kernel. The outer 16-bit setup and decompressor use Kbuild's toolchain.

The [configuration-specific patch](../scripts/linux-7.4-hip.patch) makes disabled paths and empty sysctl tables explicit, uses WARN_ON_ONCE for seqlock optimizer checks and supplies a freestanding vDSO copy routine. It also works around incorrect code generation for namespace initializers, the MSR_STAR union and file descriptor publication. GPUCC uses `-mdirect-extern-access` for RIP-relative external data in startup code and the vDSO. These results cover this patched configuration only. Use a VM for testing.

### Timing and verification

Three fresh output directories took **3.185, 4.947 and 3.123 seconds** (median **3.185 s**). The timer covers HIP compilation, vDSO linking and generation, and startup object processing. It excludes the initial Kbuild reference, final kernel link, packaging and VM tests. The linked images varied between runs. Each extracted payload matched its own HIP build.

Each image booted under QEMU 10.0.13 with TCG, `-cpu max` and 512 MiB RAM. A static PID 1 forked, opened the input, ran the HIP-built SQLite 3.47.2 shell on 10,000 rows and requested a reboot. The serial output matched the GCC reference kernel byte for byte. Both VMs used the same userspace. The test also passed with QEMU 10.2.3. These checks do not establish general kernel correctness.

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

### Reproduce

Start in the repository root with the HIP compiler built and an unpacked Linux 7.4 release. Use a disposable in-tree build. The commands patch sources and replace generated vDSO data, vmlinux and bzImage in that tree. Keep the output directory outside it.

```bash
k=/path/to/linux-7.4
cp docs/linux-7.4-defconfig "$k/.config"
make -C "$k" olddefconfig
make -C "$k" -j14 bzImage
cp "$k/arch/x86/boot/bzImage" build/gcc.bzImage
patch -d "$k" -p1 < scripts/linux-7.4-hip.patch
python3 scripts/linux_hip.py "$k" build/linux-hip-1
```

For subsequent runs use a fresh output directory and skip the reference build and patch. The output includes source lists, thin archives, vmlinux.map, vmlinux.unstripped, vmlinux and bzImage. For a boot fault, resolve the serial RIP with `addr2line -fe build/linux-hip-1/vmlinux.unstripped ADDRESS`.

Use the SQLite objects from the earlier recipe. The VM requires static binaries and a libc and compiler runtime compatible with the emulated CPU. Testing used generic x86-64 Debian glibc 2.41 and libgcc 14 static libraries because the host runtime used AVX-512 instructions unavailable under TCG.

```bash
gcc -static -march=x86-64 tests/linux_init.c -o build/linux-init
gcc -static sqlout/sqlite3.o sqlout/shell.o -lm -lpthread -ldl -o build/sqlite-static
bash tests/linux_hip.sh "$k" build/linux-init build/sqlite-static \
    build/gcc.bzImage build/linux-hip-1/bzImage
```

### Earlier mixed build

The original benchmark used [46 GCC objects](linux-7.4-gcc.txt) within the 617-file set. Nine objects had unresolved references and 37 were kept on GCC during boot debugging. This smaller workload has separate timings.

| Compilation of the same 571 C files | Time |
|---|---:|
| GCC with Kbuild flags, -Os, 16 workers, one run | 14.95 s |
| GPUCC cold compiler wall, one run | 2.05 s |
| GPUCC warm client process, three runs | 2.42, 2.32, 1.87 s |
| GPUCC warm GPU stages, three runs | 1.67, 1.68, 1.71 s |

These times exclude the 46 GCC fallback objects, linking, objtool and packaging. The upstream Linux 6.12.6 benchmark uses a different kernel, configuration and file set.
