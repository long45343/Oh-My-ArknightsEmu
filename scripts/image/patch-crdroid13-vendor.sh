#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TARGET_IMG="${1:-$REPO_ROOT/guest/crdroid13/vendor_crdroid13.img}"
PATCH_TMP="$(mktemp -d /tmp/cr13-patch.XXXXXX)"
WORK_DIR="$PATCH_TMP/work"
TMP_DIR="$PATCH_TMP/build"
SRC_MNT="$PATCH_TMP/src_mnt"
CHK_MNT="$PATCH_TMP/chk_mnt"
OUT_IMG="$PATCH_TMP/out.img"

cleanup() {
    cd / || true
    umount "$CHK_MNT" 2>/dev/null || true
    umount "$SRC_MNT" 2>/dev/null || true
    rm -rf "$PATCH_TMP" 2>/dev/null || true
}
trap cleanup EXIT

mkdir -p "$SRC_MNT" "$CHK_MNT" "$TMP_DIR"
cleanup

echo "=== 1. Build & unit-test libOpenglSystemCommon.so Phase 6 trampolines ==="
cat > "$TMP_DIR/p6_tramps.s" <<'ASM'
.code64

.section .cave_as_write,"ax",@progbits
.globl as_write_fully_hook
# rdi = AddressSpaceStream* this, rsi = const void* buf, rdx = size_t len
as_write_fully_hook:
    testq %rdx, %rdx
    jne 1f
    xorl %eax, %eax
    ret
1:
    testq %rsi, %rsi
    je .Las_write_fallback
    cmpb $0x0, 0x98(%rdi)
    jne .Las_write_fallback
    cmpq $0xf8000, %rdx
    ja .Las_write_flush_fallback
    pushq %rbp
    movq %rsp, %rbp
    pushq %rbx
    pushq %r12
    movq %rsi, %rbx
    movq %rdx, %r12
    movq %rdx, %rsi
    callq iostream_alloc
    testq %rax, %rax
    je .Las_write_oom
    movq %rax, %rdi
    movq %rbx, %rsi
    movq %r12, %rdx
    callq memcpy_plt
    xorl %eax, %eax
    popq %r12
    popq %rbx
    popq %rbp
    ret
.Las_write_oom:
    movl $-1, %eax
    popq %r12
    popq %rbx
    popq %rbp
    ret
.Las_write_flush_fallback:
    pushq %rdi
    pushq %rsi
    pushq %rdx
    callq iostream_flush
    popq %rdx
    popq %rsi
    popq %rdi
.Las_write_fallback:
    pushq %rbp
    movq %rsp, %rbp
    pushq %r15
    pushq %r14
    jmp as_write_cont

.section .cave_as_read,"ax",@progbits
.globl as_read_fully_hook
as_read_fully_hook:
    cmpq $0x0, 0x8(%rdi)
    je 1f
    movq 0x18(%rdi), %rax
    cmpq 0x20(%rdi), %rax
    je 1f
    pushq %rdi
    pushq %rsi
    pushq %rdx
    callq iostream_flush
    popq %rdx
    popq %rsi
    popq %rdi
1:
    pushq %rbp
    movq %rsp, %rbp
    pushq %r15
    pushq %r14
    jmp as_read_cont

.section .cave_vg_write,"ax",@progbits
.globl vg_write_fully_hook
vg_write_fully_hook:
    cmpq $0x0, 0x8(%rdi)
    je 1f
    cmpq 0x8(%rdi), %rsi
    je 1f
    movq 0x18(%rdi), %rax
    cmpq 0x20(%rdi), %rax
    je 1f
    pushq %rdi
    pushq %rsi
    pushq %rdx
    callq iostream_flush
    popq %rdx
    popq %rsi
    popq %rdi
1:
    pushq %rbp
    movq %rsp, %rbp
    pushq %r15
    pushq %r14
    jmp vg_write_cont

.section .cave_as_commit,"ax",@progbits
.globl as_commit_and_read_hook
as_commit_and_read_hook:
    movq $0x0, 0x8(%r15)
    movq $0x0, 0x20(%r15)
    movq (%r15), %rax
    movq %r15, %rdi
    movq %r14, %rsi
    movq %rbx, %rdx
    jmp as_commit_cont
ASM

cat > "$TMP_DIR/p6_tramps.ld" <<'LD'
SECTIONS {
    . = 0xdb200;
    .cave_as_write : { *(.cave_as_write) }
    . = 0xdb280;
    .cave_as_read : { *(.cave_as_read) }
    . = 0xdb2c0;
    .cave_vg_write : { *(.cave_vg_write) }
    . = 0xdb300;
    .cave_as_commit : { *(.cave_as_commit) }

    iostream_alloc = 0xa5960;
    iostream_flush = 0xa5a00;
    memcpy_plt     = 0xdb170;
    as_write_cont  = 0xc8208;
    as_read_cont   = 0xc7e48;
    vg_write_cont  = 0xa62d8;
    as_commit_cont = 0xc8ab2;
}
LD

as --64 "$TMP_DIR/p6_tramps.s" -o "$TMP_DIR/p6_tramps.o"
ld -T "$TMP_DIR/p6_tramps.ld" "$TMP_DIR/p6_tramps.o" -o "$TMP_DIR/p6_tramps.elf"
for sec in cave_as_write cave_as_read cave_vg_write cave_as_commit; do
    objcopy -O binary --only-section=".$sec" "$TMP_DIR/p6_tramps.elf" "$TMP_DIR/$sec.bin"
done

C_AW=$(stat -c%s "$TMP_DIR/cave_as_write.bin")
C_AR=$(stat -c%s "$TMP_DIR/cave_as_read.bin")
C_VW=$(stat -c%s "$TMP_DIR/cave_vg_write.bin")
C_AC=$(stat -c%s "$TMP_DIR/cave_as_commit.bin")
echo "Cave sizes: as_write=$C_AW (<=128), as_read=$C_AR (<=64), vg_write=$C_VW (<=64), as_commit=$C_AC (<=64)"
[ "$C_AW" -le 128 ] && [ "$C_AR" -le 64 ] && [ "$C_VW" -le 64 ] && [ "$C_AC" -le 64 ]

cat > "$TMP_DIR/test_p6_tramps.c" <<'C'
#define _GNU_SOURCE
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

typedef int (*write_fn_t)(void *stream, const void *buf, size_t len);
typedef int (*read_fn_t)(void *stream, void *buf, size_t len);

static int g_alloc_calls = 0;
static int g_flush_calls = 0;
static int g_memcpy_calls = 0;
static int g_as_write_cont = 0;
static int g_as_read_cont = 0;
static int g_vg_write_cont = 0;
static int g_tail_read_calls = 0;
static int g_bad_align = 0;
static int g_force_oom = 0;
static uint8_t *g_alloc_ret = NULL;

__attribute__((naked)) void *stub_alloc_asm(void *stream, size_t len);
void *stub_alloc_impl(void *stream, size_t len, uint64_t rsp) {
    (void)stream;
    if ((rsp & 0xfULL) != 8ULL) g_bad_align++;
    g_alloc_calls++;
    if (g_force_oom) return NULL;
    assert(len <= 0xf8000);
    return g_alloc_ret;
}
__asm__(".globl stub_alloc_asm\nstub_alloc_asm:\n  movq %rsp, %rdx\n  jmp stub_alloc_impl\n");

__attribute__((naked)) int stub_flush_asm(void *stream);
int stub_flush_impl(void *stream, uint64_t rsp) {
    uint8_t *s = (uint8_t *)stream;
    if ((rsp & 0xfULL) != 8ULL) g_bad_align++;
    g_flush_calls++;
    // simulate m_free = m_bufsize after flush
    *(uint64_t *)(s + 0x20) = *(uint64_t *)(s + 0x18);
    return 0;
}
__asm__(".globl stub_flush_asm\nstub_flush_asm:\n  movq %rsp, %rsi\n  jmp stub_flush_impl\n");

__attribute__((naked)) void *stub_memcpy_asm(void *dst, const void *src, size_t len);
void *stub_memcpy_impl(void *dst, const void *src, size_t len, uint64_t rsp) {
    if ((rsp & 0xfULL) != 8ULL) g_bad_align++;
    g_memcpy_calls++;
    return memcpy(dst, src, len);
}
__asm__(".globl stub_memcpy_asm\nstub_memcpy_asm:\n  movq %rsp, %rcx\n  jmp stub_memcpy_impl\n");

// Fallback target expects: pushed rbp, r15, r14 already on stack (4*8 + ret 8 -> rsp%16==8)
__attribute__((naked)) void stub_as_write_cont(void);
int stub_as_write_cont_impl(void *stream, const void *buf, size_t len, uint64_t rsp_at_cont) {
    (void)stream; (void)buf; (void)len;
    if ((rsp_at_cont & 0xfULL) != 0ULL) g_bad_align++;
    g_as_write_cont++;
    return 42;
}
__asm__(
    ".globl stub_as_write_cont\nstub_as_write_cont:\n"
    "  movq %rsp, %rcx\n"
    "  callq stub_as_write_cont_impl\n"
    "  popq %r14\n  popq %r15\n  popq %rbp\n  ret\n"
);

__attribute__((naked)) void stub_as_read_cont(void);
int stub_as_read_cont_impl(void *stream, void *buf, size_t len, uint64_t rsp_at_cont) {
    (void)stream; (void)buf; (void)len;
    if ((rsp_at_cont & 0xfULL) != 0ULL) g_bad_align++;
    g_as_read_cont++;
    return 77;
}
__asm__(
    ".globl stub_as_read_cont\nstub_as_read_cont:\n"
    "  movq %rsp, %rcx\n"
    "  callq stub_as_read_cont_impl\n"
    "  popq %r14\n  popq %r15\n  popq %rbp\n  ret\n"
);

__attribute__((naked)) void stub_vg_write_cont(void);
int stub_vg_write_cont_impl(void *stream, const void *buf, size_t len, uint64_t rsp_at_cont) {
    (void)stream; (void)buf; (void)len;
    if ((rsp_at_cont & 0xfULL) != 0ULL) g_bad_align++;
    g_vg_write_cont++;
    return 99;
}
__asm__(
    ".globl stub_vg_write_cont\nstub_vg_write_cont:\n"
    "  movq %rsp, %rcx\n"
    "  callq stub_vg_write_cont_impl\n"
    "  popq %r14\n  popq %r15\n  popq %rbp\n  ret\n"
);

static int tail_read_target(void *stream, void *buf, size_t len) {
    (void)stream; (void)buf; (void)len;
    g_tail_read_calls++;
    return 123;
}

__attribute__((naked)) int commit_cont_harness(void *stream, void *buf, size_t len, void *vtable_arr, void *hook);
__asm__(
    ".globl commit_cont_harness\n"
    "commit_cont_harness:\n"
    "  pushq %rbp\n"
    "  movq %rsp, %rbp\n"
    "  pushq %r15\n"
    "  pushq %r14\n"
    "  pushq %rbx\n"
    "  subq $8, %rsp\n"
    "  movq %rdi, %r15\n"
    "  movq %rsi, %r14\n"
    "  movq %rdx, %rbx\n"
    "  movq %rcx, (%r15)\n"
    "  jmp *%r8\n"
    ".globl stub_as_commit_cont\n"
    "stub_as_commit_cont:\n"
    "  movq 0x28(%rax), %rax\n"
    "  addq $8, %rsp\n"
    "  popq %rbx\n"
    "  popq %r14\n"
    "  popq %r15\n"
    "  popq %rbp\n"
    "  jmpq *%rax\n"
);

static void write_jmp64(uint8_t *at, void *dst) {
    uint64_t t = (uint64_t)(uintptr_t)dst;
    at[0] = 0x49; at[1] = 0xbb; /* movabs dst, %r11 (preserves %rax) */
    memcpy(at + 2, &t, 8);
    at[10] = 0x41; at[11] = 0xff; at[12] = 0xe3; /* jmpq *%r11 */
}

static uint8_t *load_bin(const char *path, size_t *out_len) {
    FILE *f = fopen(path, "rb");
    assert(f != NULL);
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t *b = malloc((size_t)sz);
    assert(fread(b, 1, (size_t)sz, f) == (size_t)sz);
    fclose(f);
    *out_len = (size_t)sz;
    return b;
}

int main(int argc, char **argv) {
    assert(argc == 5);
    uint8_t *base = mmap((void *)0x40000000ULL, 0x100000,
                         PROT_READ | PROT_WRITE | PROT_EXEC,
                         MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED, -1, 0);
    assert(base == (uint8_t *)0x40000000ULL);
    memset(base, 0, 0x100000);

    size_t l1, l2, l3, l4;
    uint8_t *b1 = load_bin(argv[1], &l1);
    uint8_t *b2 = load_bin(argv[2], &l2);
    uint8_t *b3 = load_bin(argv[3], &l3);
    uint8_t *b4 = load_bin(argv[4], &l4);

    write_jmp64(base + 0xa5960, stub_alloc_asm);
    write_jmp64(base + 0xa5a00, stub_flush_asm);
    write_jmp64(base + 0xdb170, stub_memcpy_asm);
    write_jmp64(base + 0xc8208, stub_as_write_cont);
    write_jmp64(base + 0xc7e48, stub_as_read_cont);
    write_jmp64(base + 0xa62d8, stub_vg_write_cont);

    // For commit_and_read test: patch stub_as_commit_cont destination directly at 0xc8ab2
    extern uint8_t stub_as_commit_cont[];
    write_jmp64(base + 0xc8ab2, stub_as_commit_cont);

    memcpy(base + 0xdb200, b1, l1);
    memcpy(base + 0xdb280, b2, l2);
    memcpy(base + 0xdb2c0, b3, l3);
    memcpy(base + 0xdb300, b4, l4);

    write_fn_t as_write = (write_fn_t)(base + 0xdb200);
    read_fn_t  as_read  = (read_fn_t)(base + 0xdb280);
    write_fn_t vg_write = (write_fn_t)(base + 0xdb2c0);
    void *as_commit_hook = (void *)(base + 0xdb300);

    uint8_t *stream = calloc(1, 0x200);
    g_alloc_ret = calloc(1, 0x1000);
    uint8_t src[256];
    for (int i = 0; i < 256; i++) src[i] = (uint8_t)(i ^ 0x5a);

    // 1. writeFully len == 0 -> immediate 0
    assert(as_write(stream, src, 0) == 0);
    assert(g_alloc_calls == 0 && g_as_write_cont == 0);

    // 2. writeFully len <= 992 KiB -> alloc + memcpy
    assert(as_write(stream, src, 64) == 0);
    assert(g_alloc_calls == 1 && g_memcpy_calls == 1);
    assert(memcmp(g_alloc_ret, src, 64) == 0);

    // 3. writeFully OOM -> returns -1 cleanly
    g_force_oom = 1;
    assert(as_write(stream, src, 32) == -1);
    g_force_oom = 0;

    // 4. writeFully len > 992 KiB -> flush + fallback
    assert(as_write(stream, src, 0xf8001) == 42);
    assert(g_flush_calls == 1 && g_as_write_cont == 1);

    // 5. writeFully NULL buf or m_usingTmpBuf != 0 -> direct fallback (no flush)
    assert(as_write(stream, NULL, 16) == 42);
    assert(g_flush_calls == 1 && g_as_write_cont == 2);
    stream[0x98] = 1;
    assert(as_write(stream, src, 16) == 42);
    assert(g_flush_calls == 1 && g_as_write_cont == 3);
    stream[0x98] = 0;

    // 6. readFully: clean m_buf -> no flush; dirty m_buf -> flush + fallback
    *(uint64_t *)(stream + 0x08) = (uint64_t)(uintptr_t)g_alloc_ret;
    *(uint64_t *)(stream + 0x18) = 1024;
    *(uint64_t *)(stream + 0x20) = 1024;
    assert(as_read(stream, src, 16) == 77);
    assert(g_flush_calls == 1 && g_as_read_cont == 1);
    *(uint64_t *)(stream + 0x20) = 900;
    assert(as_read(stream, src, 16) == 77);
    assert(g_flush_calls == 2 && g_as_read_cont == 2);
    assert(*(uint64_t *)(stream + 0x20) == 1024);

    // 7. vg_write: buf == m_buf skips flush; buf != m_buf with dirty m_buf flushes
    *(uint64_t *)(stream + 0x20) = 900;
    assert(vg_write(stream, g_alloc_ret, 16) == 99);
    assert(g_flush_calls == 2 && g_vg_write_cont == 1);
    assert(vg_write(stream, src, 16) == 99);
    assert(g_flush_calls == 3 && g_vg_write_cont == 2);

    // 8. commitBufferAndReadFully hook clears 0x8 & 0x20 and tail-calls vtable[0x28]
    void *vt[16] = {0};
    vt[0x28 / 8] = (void *)tail_read_target;
    *(uint64_t *)(stream + 0x08) = 0x123456ULL;
    *(uint64_t *)(stream + 0x20) = 512;
    assert(commit_cont_harness(stream, src, 32, vt, as_commit_hook) == 123);
    assert(*(uint64_t *)(stream + 0x08) == 0);
    assert(*(uint64_t *)(stream + 0x20) == 0);
    assert(g_tail_read_calls == 1);

    // 9. HostConnection::connect ASG bypass bytes (0xa4621..0xa4678 layout check)
    // Layout mirrors libOpenglSystemCommon.so:
    //   +0x00 (0xa4621): 41 bf 04 00 00 00   mov $4, %r15d
    //   +0x06 (0xa4627): 74 4f               je  +0x4f (-> +0x57 == 0xa4678)
    //   +0x08 (0xa4629): [13B ASG PATCH]     80 fb 1c 74 4a 41 bf 03 00 00 00 eb 42
    //   +0x57 (0xa4678): 44 89 f8            mov %r15d, %eax
    //   +0x5a:           c3                  ret
    uint8_t *asg_page = base + 0x20000;
    uint8_t asg_snip[] = {
        0x41, 0x83, 0xfe, 0x03,             // cmp $3, %r14d
        0x41, 0xbf, 0x04, 0x00, 0x00, 0x00, // mov $4, %r15d
        0x74, 0x4f,                         // je  0xa4678 (+0x4f from +0x0c)
        0x80, 0xfb, 0x1c,                   // cmp $0x1c, %bl ("virtio-gpu-asg" SSO len)
        0x74, 0x4a,                         // je  0xa4678 (+0x4a)
        0x41, 0xbf, 0x03, 0x00, 0x00, 0x00, // mov $3, %r15d
        0xeb, 0x42,                         // jmp 0xa4678 (+0x42)
    };
    memset(asg_page, 0xcc, 0x100);
    memcpy(asg_page, asg_snip, sizeof(asg_snip));
    // exit stub at exact relative offset +0x5b (0x04 cmp + 0x06 mov + 0x02 je + 0x4f = 0x5b)
    asg_page[0x5b] = 0x44; asg_page[0x5c] = 0x89; asg_page[0x5d] = 0xf8; // mov %r15d, %eax
    asg_page[0x5e] = 0xc3;                                             // ret
    int (*eval_asg)(int capset, uint8_t sso_bl) = NULL;
    // Small wrapper calling asg_page with %r14d=capset, %bl=sso_bl, callee-saved regs preserved
    uint8_t *asg_wrap = base + 0x20100;
    uint8_t wrap_code[] = {
        0x53,                         // push %rbx
        0x41, 0x56,                   // push %r14
        0x41, 0x57,                   // push %r15
        0x41, 0x89, 0xfe,             // mov %edi, %r14d
        0x40, 0x88, 0xf3,             // mov %sil, %bl (REX 0x40 selects %sil rather than %dh!)
        0xe8, 0xf0, 0xfe, 0xff, 0xff, // call asg_page (-0x110 from +0x10 -> 0x20000)
        0x41, 0x5f,                   // pop %r15
        0x41, 0x5e,                   // pop %r14
        0x5b,                         // pop %rbx
        0xc3                          // ret
    };
    memcpy(asg_wrap, wrap_code, sizeof(wrap_code));
    eval_asg = (int (*)(int, uint8_t))asg_wrap;
    assert(eval_asg(3, 0x1e) == 4); // kCapsetGfxStreamVulkan -> ASG even without asg prop
    assert(eval_asg(0, 0x1c) == 4); // kCapsetNone + "virtio-gpu-asg" -> ASG!
    assert(eval_asg(0, 0x1e) == 3); // kCapsetNone + "virtio-gpu-pipe" -> Pipe!

    assert(g_bad_align == 0);
    printf("ALL 9 PHASE6+ASG TRAMPOLINE TESTS PASSED (align_errs=%d)\n", g_bad_align);
    return 0;
}
C

gcc -O2 -Wall -Wextra -no-pie "$TMP_DIR/test_p6_tramps.c" -o "$TMP_DIR/test_p6_tramps"
"$TMP_DIR/test_p6_tramps" \
    "$TMP_DIR/cave_as_write.bin" \
    "$TMP_DIR/cave_as_read.bin" \
    "$TMP_DIR/cave_vg_write.bin" \
    "$TMP_DIR/cave_as_commit.bin"

echo "=== 2. Mount $TARGET_IMG and apply Phase 6 + T4 pacing patches ==="
mount -t erofs -o ro,loop "$TARGET_IMG" "$SRC_MNT"
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"
cp -a "$SRC_MNT/." "$WORK_DIR/"

SO_SYS="$WORK_DIR/lib64/libOpenglSystemCommon.so"
SO_ENC="$WORK_DIR/lib64/libGLESv2_enc.so"
PROP_FILE="$WORK_DIR/build.prop"

python3 - "$SO_SYS" "$SO_ENC" "$PROP_FILE" \
    "$TMP_DIR/cave_as_write.bin" "$TMP_DIR/cave_as_read.bin" \
    "$TMP_DIR/cave_vg_write.bin" "$TMP_DIR/cave_as_commit.bin" <<'PY'
import struct
import sys

sys_path, enc_path, prop_path, p_aw, p_ar, p_vw, p_ac = sys.argv[1:8]

# --- A. Patch libOpenglSystemCommon.so ---
sys_b = bytearray(open(sys_path, "rb").read())
assert len(sys_b) == 924600, f"Unexpected libOpenglSystemCommon.so size: {len(sys_b)}"

# Verify PT_LOAD[2] phdr at 0xb0 and expand filesz/memsz 0x4f1b0 -> 0x4f400 (covers 0xdb200..0xdb400 < 0xdc000)
ph2 = struct.unpack_from("<IIQQQQQQ", sys_b, 0xb0)
if ph2[:7] == (1, 5, 0x8c000, 0x8c000, 0x8c000, 0x4f1b0, 0x4f1b0):
    assert sys_b[0xdb1b0:0xdc000] == b"\x00" * (0xdc000 - 0xdb1b0), "Slack 0xdb1b0..0xdc000 not zero!"
    struct.pack_into("<QQ", sys_b, 0xb0 + 32, 0x4f400, 0x4f400)
elif ph2[:7] == (1, 5, 0x8c000, 0x8c000, 0x8c000, 0x4f400, 0x4f400):
    print("PT_LOAD[2] already expanded to 0x4f400")
else:
    raise AssertionError(f"Unexpected PT_LOAD[2]: {ph2}")

caves = [
    (0xdb200, open(p_aw, "rb").read()),
    (0xdb280, open(p_ar, "rb").read()),
    (0xdb2c0, open(p_vw, "rb").read()),
    (0xdb300, open(p_ac, "rb").read()),
]
for addr, blob in caves:
    sys_b[addr:addr+len(blob)] = blob

hooks = [
    ("AS::writeFully", 0xc8200, bytes.fromhex("554889e541574156"), 8, 0xdb200),
    ("AS::readFully",  0xc7e40, bytes.fromhex("554889e541574156"), 8, 0xdb280),
    ("VG::writeFully", 0xa62d0, bytes.fromhex("554889e541574156"), 8, 0xdb2c0),
    ("AS::commitAndRead", 0xc8aa6, bytes.fromhex("498b074c89ff4c89f64889da"), 12, 0xdb300),
]
for name, off, expected, total_len, target in hooks:
    cur = bytes(sys_b[off:off+total_len])
    rel = target - (off + 5)
    patch = b"\xe9" + struct.pack("<i", rel) + (b"\x90" * (total_len - 5))
    if cur == expected:
        sys_b[off:off+total_len] = patch
    elif cur == patch:
        print(f"Hook {name} already installed")
    else:
        raise AssertionError(f"Mismatch at {name} (0x{off:x}): got {cur.hex()}")

# Force ASG stream when ro.boot.hardware.gltransport == "virtio-gpu-asg" (SSO bl==0x1c),
# bypassing ro.hardware.egl == "angle" check for GLES/EGL (kCapsetNone) callers.
asg_off = 0xa4629
asg_orig = bytes.fromhex("a8017409488b8dc8feffffeb07")
asg_patch = bytes.fromhex("80fb1c744a41bf03000000eb42")
asg_cur = bytes(sys_b[asg_off:asg_off+len(asg_orig)])
if asg_cur == asg_orig:
    sys_b[asg_off:asg_off+len(asg_patch)] = asg_patch
elif asg_cur == asg_patch:
    print("HostConnection::connect ASG force patch already installed")
else:
    raise AssertionError(f"Mismatch at HostConnection::connect+asg (0x{asg_off:x}): got {asg_cur.hex()}")

open(sys_path, "wb").write(sys_b)
print(f"Patched {sys_path}: PT_LOAD[2]=0x4f400, 4 Phase6 hooks + HostConnection::connect ASG patch installed")

# --- B. Patch libGLESv2_enc.so (6 flush() -> nop; nop) ---
enc_b = bytearray(open(enc_path, "rb").read())
assert len(enc_b) == 1757704, f"Unexpected libGLESv2_enc.so size: {len(enc_b)}"

prefix = bytes.fromhex("4889df488b4068")
flush_sites = [
    ("glBufferSubData_enc#1", 0xc1b52),
    ("glBufferSubData_enc#2", 0xc1b91),
    ("glUnmapBufferAsyncAEMU_enc#1", 0xdd4db),
    ("glUnmapBufferAsyncAEMU_enc#2", 0xdd51e),
    ("glFlushMappedBufferRangeAEMU2_enc#1", 0xdd6c8),
    ("glFlushMappedBufferRangeAEMU2_enc#2", 0xdd707),
]
for label, call_off in flush_sites:
    assert bytes(enc_b[call_off-7:call_off]) == prefix, f"Prefix mismatch before {label}@0x{call_off:x}"
    cur_call = bytes(enc_b[call_off:call_off+2])
    if cur_call == b"\xff\xd0":
        enc_b[call_off:call_off+2] = b"\x90\x90"
    elif cur_call == b"\x90\x90":
        pass
    else:
        raise AssertionError(f"Expected ff d0 or 90 90 at {label}@0x{call_off:x}, got {cur_call.hex()}")

open(enc_path, "wb").write(enc_b)
print(f"Patched {enc_path}: 6 flush() call sites NOPed (idempotent)")

# --- C. Patch build.prop (T4 frame pacing) ---
lines = open(prop_path, "r", encoding="utf-8", errors="replace").read().splitlines()
new_lines = []
saw_sync = False
for line in lines:
    if line.startswith("ro.surface_flinger.running_without_sync_framework="):
        new_lines.append("ro.surface_flinger.running_without_sync_framework=false")
        saw_sync = True
    elif line in ("debug.sf.latch_unsignaled=1", "debug.sf.disable_backpressure=1"):
        continue
    else:
        new_lines.append(line)
assert saw_sync, "ro.surface_flinger.running_without_sync_framework missing in build.prop!"
open(prop_path, "w", encoding="utf-8", newline="\n").write("\n".join(new_lines) + "\n")
print(f"Patched {prop_path}: running_without_sync_framework=false, removed latch_unsignaled & disable_backpressure")
PY

echo "=== 3. Disassembly verification ==="
objdump -d --start-address=0xa4616 --stop-address=0xa4695 "$SO_SYS"
objdump -d --start-address=0xc8200 --stop-address=0xc8210 "$SO_SYS"
objdump -d --start-address=0xc7e40 --stop-address=0xc7e50 "$SO_SYS"
objdump -d --start-address=0xa62d0 --stop-address=0xa62e0 "$SO_SYS"
objdump -d --start-address=0xc8aa0 --stop-address=0xc8ac2 "$SO_SYS"
python3 - "$SO_SYS" "$TMP_DIR/caves_chk.bin" <<'PY'
import sys
open(sys.argv[2], "wb").write(open(sys.argv[1], "rb").read()[0xdb200:0xdb320])
PY
objdump -D -b binary -m i386:x86-64 --adjust-vma=0xdb200 "$TMP_DIR/caves_chk.bin"
objdump -d --start-address=0xc1b4b --stop-address=0xc1b98 "$SO_ENC"
grep -E "running_without_sync_framework|latch_unsignaled|disable_backpressure|game_default_frame_rate" "$PROP_FILE"

echo "=== 4. Preserve SELinux labels & repack EROFS ==="
python3 $SCRIPT_DIR/copy_labels.py "$SRC_MNT" "$WORK_DIR" /vendor

rm -f "$OUT_IMG"
mkfs.erofs -zlz4 -U 8976B859-EC4F-6E49-AAA6-E8261CC30BDD --mount-point=/vendor "$OUT_IMG" "$WORK_DIR" >/dev/null

echo "=== 5. Verify repacked xattrs ==="
mount -t erofs -o ro,loop "$OUT_IMG" "$CHK_MNT"
for rel in lib64/libGLESv2_enc.so lib64/libOpenglSystemCommon.so; do
    CHK_XATTR=$(getfattr -d -m - "$CHK_MNT/$rel" 2>/dev/null || true)
    echo "CHK $rel: $CHK_XATTR"
    echo "$CHK_XATTR" | grep -q "same_process_hal_file"
done
echo "CHK build.prop: $(getfattr -d -m - "$CHK_MNT/build.prop" 2>/dev/null || true)"
grep -E "^ro\.surface_flinger\.running_without_sync_framework=false$" "$CHK_MNT/build.prop"

cd /
umount "$CHK_MNT"
umount "$SRC_MNT"

cp -f "$OUT_IMG" "$TARGET_IMG"
ls -lh "$TARGET_IMG"
echo "PATCH_SUCCESS: $TARGET_IMG"
