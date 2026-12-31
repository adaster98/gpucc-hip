#include <stdio.h>
#include <stdint.h>

// 1. File-scope asm(...) defining an actual callable x86-64 function!
asm(
    ".text\n"
    ".globl file_scope_add42\n"
    ".type file_scope_add42, @function\n"
    "file_scope_add42:\n"
    "  lea 42(%rdi), %rax\n"
    "  ret\n"
);
extern long file_scope_add42(long x);

static uint64_t g_counter = 100;

static int callee_fn(int x) { return x * 5; }

// 2. Basic + matching + named + modifiers (%b/%w/%k/%q)
int test_basic_and_modifiers(void) {
    uint64_t a = 10, b = 32, out = 0;
    asm volatile("addq %[rhs], %[acc]" : [acc] "=r"(out) : "0"(a), [rhs] "r"(b));
    if (out != 42) return 1;

    uint64_t x = 7;
    asm volatile("addq %1, %0" : "+r"(x) : "i"(15));
    if (x != 22) return 2;

    uint64_t v = 0x1122334455667788ULL;
    uint8_t lo8 = 0;
    uint32_t lo32 = 0;
    asm volatile(
        "movb %b[src], %b[d8]\n\t"
        "movl %k[src], %k[d32]"
        : [d8] "=q"(lo8), [d32] "=r"(lo32)
        : [src] "r"(v)
    );
    if (lo8 != 0x88 || lo32 != 0x55667788u) return 3;
    return 0;
}

// 3. Fixed regs (rdtsc =a/=d, cpuid =a/=b/=c/=d preserving RBX!)
int test_fixed_regs_and_clobbers(void) {
    uint32_t lo = 0, hi = 0;
    asm volatile("rdtsc" : "=a"(lo), "=d"(hi));
    uint64_t t1 = ((uint64_t)hi << 32) | lo;
    asm volatile("rdtsc" : "=a"(lo), "=d"(hi));
    uint64_t t2 = ((uint64_t)hi << 32) | lo;
    if (t2 < t1) return 1;

    // CPUID leaf 0 uses EAX, EBX, ECX, EDX -> MUST preserve callee-saved RBX!
    uint32_t eax = 0, ebx = 0, ecx = 0, edx = 0;
    asm volatile("cpuid"
        : "=a"(eax), "=b"(ebx), "=c"(ecx), "=d"(edx)
        : "0"(0));
    if (eax == 0) return 2;

    // Explicit callee-saved clobber test
    uint64_t r = 99;
    asm volatile("movq $1234, %%r12\n\taddq %%r12, %0" : "+r"(r) : : "r12", "r13", "rbx", "memory");
    if (r != 1333) return 3;
    return 0;
}

// 4. Memory operands (+m, m on local & global) + lock cmpxchg + lock xadd
int test_memory_and_atomics(void) {
    uint64_t local_v = 50;
    asm volatile("lock addq $7, %0" : "+m"(local_v) : : "memory");
    if (local_v != 57) return 1;

    asm volatile("lock addq $23, %0" : "+m"(g_counter) : : "memory");
    if (g_counter != 123) return 2;

    // lock cmpxchg
    uint32_t target = 10, old = 10, nw = 99;
    asm volatile("lock cmpxchgl %2, %1"
        : "+a"(old), "+m"(target)
        : "r"(nw)
        : "memory");
    if (old != 10 || target != 99) return 3;

    // failed cmpxchg
    old = 10; nw = 55;
    asm volatile("lock cmpxchgl %2, %1"
        : "+a"(old), "+m"(target)
        : "r"(nw)
        : "memory");
    if (old != 99 || target != 99) return 4;
    return 0;
}

// 5. GCC flag outputs (=@ccc / =@ccz / =@ccnz) — used by Linux bitops & atomic_dec_and_test!
int test_flag_outputs(void) {
    uint64_t mask = (1ULL << 5);
    uint8_t bit5 = 0, bit4 = 1;
    asm volatile("btq %2, %1" : "=@ccc"(bit5) : "m"(mask), "Ir"(5));
    asm volatile("btq %2, %1" : "=@ccc"(bit4) : "m"(mask), "Ir"(4));
    if (bit5 != 1 || bit4 != 0) return 1;

    // atomic_dec_and_test pattern
    int cnt = 2;
    uint8_t is_zero = 0;
    asm volatile("decl %0" : "+m"(cnt), "=@ccz"(is_zero) : : "memory");
    if (cnt != 1 || is_zero != 0) return 2;
    asm volatile("decl %0" : "+m"(cnt), "=@ccz"(is_zero) : : "memory");
    if (cnt != 0 || is_zero != 1) return 3;
    return 0;
}

// 6. asm goto + %l[label] + .pushsection / .popsection + %= + %c0 call!
int test_asm_goto_and_sections(int flag) {
    int res = 0;
    asm volatile goto(
        "testl %[f], %[f]\n\t"
        "jnz %l[taken]\n\t"
        ".pushsection .note.test_jump,\"a\"\n\t"
        ".long %l[taken] - .\n\t"
        ".popsection\n\t"
        :
        : [f] "r"(flag)
        : "cc"
        : taken
    );
    res = 10;
    goto done;
taken:
    res = 20;
done:
    if ((flag && res != 20) || (!flag && res != 10)) return 1;

    // %c0 symbol call + %= unique label
    int call_ret = 0;
    asm volatile(
        "jmp 1f\n"
        ".Luniq_%=:\n"
        "1:\n\t"
        "call %c[fn]"
        : "=a"(call_ret)
        : [fn] "i"(callee_fn), "D"(9)
        : "rcx", "rdx", "rsi", "r8", "r9", "r10", "r11", "memory"
    );
    if (call_ret != 45) return 2;

    // Call again to verify %= generates a DIFFERENT label!
    int call_ret2 = 0;
    asm volatile(
        "jmp 1f\n"
        ".Luniq_%=:\n"
        "1:\n\t"
        "call %c[fn]"
        : "=a"(call_ret2)
        : [fn] "i"(callee_fn), "D"(11)
        : "rcx", "rdx", "rsi", "r8", "r9", "r10", "r11", "memory"
    );
    if (call_ret2 != 55) return 3;
    return 0;
}

// Repeated macro expansions must jump to their own local label.
#define LOCAL_STEP(n) do { \
    __label__ done; \
    asm goto ("jmp %l[done]" : : : : done); \
    return 99; \
    done: value += (n); \
} while (0)

static int test_local_labels(void) {
    int value = 0;
    LOCAL_STEP(1);
    LOCAL_STEP(2);
    return value != 3;
}

int main(void) {
    if (test_local_labels()) { printf("FAIL local labels\n"); return 1; }
    int e;
    if ((e = (file_scope_add42(100) != 142))) { printf("FAIL file_scope: %d\n", e); return 1; }
    if ((e = test_basic_and_modifiers()))     { printf("FAIL basic: %d\n", e); return 1; }
    if ((e = test_fixed_regs_and_clobbers())) { printf("FAIL fixed: %d\n", e); return 1; }
    if ((e = test_memory_and_atomics()))      { printf("FAIL mem: %d\n", e); return 1; }
    if ((e = test_flag_outputs()))            { printf("FAIL flags: %d\n", e); return 1; }
    if ((e = test_asm_goto_and_sections(0)))  { printf("FAIL goto0: %d\n", e); return 1; }
    if ((e = test_asm_goto_and_sections(1)))  { printf("FAIL goto1: %d\n", e); return 1; }
    printf("INLINE ASM TORTURE SUITE: ALL PASSED\n");
    return 0;
}
