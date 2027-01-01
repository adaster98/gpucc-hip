# gpucc-hip

<p align="center">
  <img src="assets/banner.png" alt="gpucc — compiling C at shader speed" width="100%">
</p>

<p align="center">
  <strong>An experimental C99 / GNU-C compiler that runs its entire pipeline on a GPU with CUDA or HIP.</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License"></a>
</p>

<p align="center">
  <a href="docs/architecture.md">Architecture</a> &middot;
  <a href="docs/benchmarks.md">Benchmarks</a> &middot;
  <a href="docs/linux-kernel.md">Linux Kernel Boot</a> &middot;
  <a href="docs/daemon.md">Daemon Mode</a>
</p>

---

**`gpucc`** is an end-to-end C compiler written in CUDA where **preprocessing, lexing, structural indexing, type/declaration analysis, parsing, IR optimization, register allocation, x86-64 code generation, and ELF64 `.o` emission** all execute directly on the GPU.

The host CPU does zero C parsing or codegen: it copies deduplicated source bytes to VRAM once, launches the CUDA compiler kernels, and writes the resulting ELF64 objects to disk.

### Radeon RX 9070 XT results

This fork adds a HIP backend for Wave32. On the RX 9070 XT, SQLite 3.47.2 compiled in **88.89 ms** median with a warm daemon. All 14 builds matched GCC on a 10,107-line SQL output check.

**Unmodified Linux 6.12.6 boots on both SMP and UP configurations.** The RX 9070 XT compiled all 1,506 C objects for the SMP kernel and all 1,093 for UP, plus three embedded vDSO inputs per build. The two-CPU QEMU guest matched the GCC reference on the [SMP and SQLite checks](docs/hip.md#linux-6126-on-the-rx-9070-xt).

[Measurements, test conditions and limitations](docs/hip.md) | [HIP build instructions](#amd-radeon-rx-9070-xt)

### Compile times in seconds

| Codebase | Files (HIP / CUDA) | RX 9070 XT cold | RX 9070 XT warm | RTX 3090 cold | RTX 3090 warm | GCC on EPYC, 32 jobs |
|---|---:|---:|---:|---:|---:|---:|
| SQLite 3.47 | 2 / 2 | 0.245 | **0.089** | 0.212 | 0.063 | 3.84 |
| FFmpeg 7.1 | – / 1,891 | – | – | 0.426 | 0.215 | 7.49 |
| Linux 6.12.6 UP | 1,093 / 695 | 1.257 | **0.755** | 0.544 | 0.246 | 11.55 |
| Linux 6.12.6 SMP | 1,506 / 1,648 | 1.457 | **0.867** | 1.100 | 0.567 | 27.60 |

With [all HIP units at `-O2`](docs/hip.md#building-the-hip-compiler), warm medians were 0.089 s for SQLite, 0.704 s for UP and 1.012 s for SMP. The table uses the default build.

The Radeon FFmpeg benchmark has not been run. Cold runs start a fresh compiler. Warm runs time a client request to a running daemon, including object writes. Linux times cover the main C compilation only. The kernel configurations, file counts and hosts differ, so the rows cannot establish a GPU speed ratio.

The [Radeon measurements](docs/hip.md) are medians on a Ryzen 7 7800X3D host. [Upstream](docs/benchmarks.md) measured CUDA and GCC on an EPYC 7H12, using GCC `-O0` for SQLite and FFmpeg and `-O2` for Linux.

Upstream also reports bit-identical output against `gcc -O2` on **zlib**, **Lua 5.4**, **zstd**, and **mbedTLS**. See [docs/benchmarks.md](docs/benchmarks.md) for cold-start numbers, per-stage timings, and generated binary performance.

> [!WARNING]
> **`gpucc` is an experimental, very early-stage implementation.** It was built as a proof of concept to explore compiling real-world C codebases on a GPU. Expect rough edges, incomplete language coverage, and breaking changes. Do not use it for production builds (unless you're in a hurry and need to compile a bootable Linux kernel within a second for whatever reason; who am I to judge).

---

## Quickstart

### AMD Radeon RX 9070 XT

The experimental HIP build targets Wave32 on `gfx1201`. It requires Linux x86-64, an AVX2 host, ROCm with `hipcc`, hipCUB, rocPRIM and a host C compiler for linking. Use the default Arch D backend for the regression suites.

```bash
# Only if hipCUB and rocPRIM headers are missing (requires Git with clone --revision)
bash scripts/hip_headers.sh

make -j4 hip
make test-hip
./build/gpucc-hip hello.c -o hello && ./hello
```

On systems with several GPUs, set `HIP_VISIBLE_DEVICES` to the Radeon device index. Set `GPUCC_TRACE=1` for per-stage diagnostics. The HIP scheduler groups work by block index. The frontend and Arch D default to `-O1`. The [verified `-O2` build](docs/hip.md#building-the-hip-compiler) was 1.6% slower in warm SMP GPU time. Arch C currently fails the kernel features and inline assembly tests.

### NVIDIA CUDA

**Requirements**: Linux (`x86_64`), NVIDIA GPU, CUDA Toolkit (`nvcc`), and a host C compiler (`cc`/`gcc`) for linking.

```bash
# Build gpucc (auto-detects your GPU architecture via nvidia-smi)
make -j$(nproc)

# Run the C99, kernel-features, and inline-asm torture suites
make test

# Compile and link a C program directly
./build/gpucc hello.c -o hello && ./hello

# Compile a multi-file project into .o files with per-stage GPU profiling
./build/gpucc --profile --outdir /tmp/objs -Iinclude src/*.c
```

For sub-second repeat builds (avoiding ~150 ms CUDA startup), see [Daemon Mode](docs/daemon.md).

---

## How It Works

```mermaid
flowchart LR
    VFS["Host VFS<br/>(1x H2D copy)"] --> PP["GPU Preprocessor<br/>+ Multi-PCH"]
    PP --> LEX["9-State DFA<br/>Monoid Lexer"]
    LEX --> IDX["Radix-Sort<br/>Brace Indexer"]
    IDX --> DECL["GPU Decl Pass<br/>+ Dead-Code BFS"]
    DECL --> CG["GPU Parse → IR<br/>→ RegAlloc → x86-64"]
    CG --> ELF["Parallel GPU<br/>ELF64 Emitter"]
```

- **9-State DFA Monoid Lexing**: C lexical states are packed into a 64-bit finite transformation monoid and resolved across raw source bytes via parallel prefix scan, followed by shared-memory coalesced tokenization.
- **Parallel Structural Indexing**: Brace nesting depth is computed via prefix sum and matched with a radix sort, giving every thread $O(1)$ `{` ↔ `}` jumps to skip function bodies during declaration analysis.
- **Automatic Multi-PCH in VRAM**: Common header closures (like Linux kernel headers) are preprocessed and declaration-parsed once and cloned across translation units on GPU.
- **Function- & Intra-Function Parallelism**: Live functions are work-stolen across SMs, and giant functions (such as SQLite's `sqlite3VdbeExec`) split `switch` arms across parallel GPU workers.

For the full pipeline breakdown and the four explored GPU architectures (`--arch=A|B|C|D`), see [docs/architecture.md](docs/architecture.md).

---

## Booting Linux 6.12.6 in QEMU

The [HIP build instructions](docs/hip.md#reproduce-the-kernel-build) use the configurations in this fork. The following upstream CUDA result uses a different configuration.

Upstream reports that all **1,648 C files** of an expanded `x86_64` SMP Linux 6.12.6 kernel (SMP, PCI, ACPI, VirtIO, TCP/IP, ext4, overlayfs, cgroups, io_uring, 40 crypto drivers) compile on GPU and boot cleanly in QEMU (`-smp 2`):

```text
Linux (none) 6.12.6 #2 SMP x86_64 GNU/Linux
nproc: 2 | online: 0-1
PCI devices: 8 | VirtIO devices: 2
PING 127.0.0.1: 2 packets transmitted, 2 received, 0% packet loss
crypto drivers: 40
cgroups: cpu cpuacct blkio devices freezer pids
GPUCC_VM_BOOT_OK
```

Full kernel ABI details, inline-assembly handling, and object accounting are in [docs/linux-kernel.md](docs/linux-kernel.md).

---

## Current Limitations

- **Experimental research compiler**: Built to test how far full-GPU compilation can go, not a drop-in production replacement for GCC or Clang.
- **`-O0` / `-O1` codegen tier**: Optimizes for compile speed (peepholes + loop-weighted register allocation), not `-O2`/`-O3` runtime throughput. Generated code is competitive with `gcc -O0` (and up to 50% smaller on `zstd`), but trails `gcc -O2` by ~2–7× on compute-heavy loops.
- **Minimal diagnostics**: Targets valid C99 / GNU-C codebases and does not yet produce rich human-readable syntax error messages.
- **Inline assembly**: ~92% of kernel functions emit x86-64 machine code and ELF64 directly on the GPU; the ~8% with complex directive/label GNU inline `asm` are lowered to compact slices, assembled in-process on the host CPU (`host_mini_x86_asm.hpp`), and merged in memory with zero `/usr/bin/as` forks.
- **CUDA-only**: Requires an NVIDIA GPU (`sm_75`+ tested; auto-detected by `Makefile`).

---

## Roadmap

- [ ] **Full C99 compliance**. Close remaining edge cases in preprocessor, types, and ABI lowering
- [ ] **Broader C standards**. Fuller C11, C17, and C23 support
- [ ] **Optimization levels**. `-O1` / `-O2` GPU IR passes, broader inlining, and improved register allocation
- [ ] **GPU-native linking**. Move symbol resolution and ELF linking onto the GPU alongside compilation
- [ ] **Debug symbols**. DWARF (`-g`) emission for `gdb` / profiling
- [ ] **Better diagnostics**. Source-mapped error messages, warnings, and recovery
- [ ] **Wider GPU support & tuning**. Optimize across more NVIDIA architectures, and improve HIP support beyond the tested RX 9070 XT
- [ ] **Expanded test suite**. Broader C conformance tests, fuzzing, and automated regression checks
- [ ] **C++ support**. Exploratory frontend/IR work for a practical C++ subset

---

## Documentation

- [docs/architecture.md](docs/architecture.md) — GPU frontend/backend pipeline, Multi-PCH, and repository layout
- [docs/benchmarks.md](docs/benchmarks.md) — Detailed compile-time, per-stage, and generated-binary benchmarks
- [docs/linux-kernel.md](docs/linux-kernel.md) — Compiling and booting Linux 6.12.6 in QEMU
- [docs/daemon.md](docs/daemon.md) — Resident GPU daemon & zero-CUDA `gpucc-client`

## License

[MIT](LICENSE)
