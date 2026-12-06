#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SRC_IMG="${1:-$REPO_ROOT/guest/android17/vendor17.img}"
PATCH_TMP="$(mktemp -d /tmp/a17-patch.XXXXXX)"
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
umount "$CHK_MNT" 2>/dev/null || true
umount "$SRC_MNT" 2>/dev/null || true

echo "=== 1. Assemble & link trampolines against exact ELF VMAs ==="
cat > "$TMP_DIR/trampolines.s" <<'ASM'
.code64

.section .tramp1,"ax",@progbits
.globl gen_buffers_pool
# SysV x86-64: rdi = GL2Encoder* self, esi = GLsizei n (>= 0), rdx = GLuint* buffers
gen_buffers_pool:
    testl %esi, %esi
    jnz 1f
    ret
1:
    cmpl $32, %esi
    jbe 2f
    jmpq *0xef8(%rdi)

2:
    leaq slots_base(%rip), %r8
    movl $8, %ecx
    movq %r8, %r9
3:
    cmpq %rdi, (%r9)
    je .Lfound
    addq $512, %r9
    decl %ecx
    jnz 3b

    # Claim a free slot with lock cmpxchgq
    movl $8, %ecx
    movq %r8, %r9
4:
    cmpq $0, (%r9)
    jne 5f
    xorl %eax, %eax
    lock cmpxchgq %rdi, (%r9)
    jne 5f
    movq 0xe20(%rdi), %rax
    movq %rax, 0x08(%r9)
    movl $0, 0x10(%r9)
    jmp .Lfound
5:
    addq $512, %r9
    decl %ecx
    jnz 4b

    # All 8 slots occupied -> direct host call
    jmpq *0xef8(%rdi)

.Lfound:
    # Synchronize against shared group changes
    movq 0xe20(%rdi), %rax
    cmpq %rax, 0x08(%r9)
    je 6f
    movl $0, 0x10(%r9)
    movq %rax, 0x08(%r9)
6:
    movl 0x10(%r9), %ecx
    cmpl %esi, %ecx
    jb .Lneed_refill

    # Fast path: pop n IDs without pushing callee-saved regs
    subl %esi, %ecx
    movl %ecx, 0x10(%r9)
    leaq 0x18(%r9,%rcx,4), %r10
    xorl %eax, %eax
7:
    movl (%r10,%rax,4), %r11d
    movl %r11d, (%rdx,%rax,4)
    addq $1, %rax
    cmpl %esi, %eax
    jb 7b
    ret

.Lneed_refill:
    # Odd number of 8-byte pushes (5) keeps rsp 16-byte aligned before callq
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq %rdi, %rbx
    movl %esi, %r12d
    movq %rdx, %r13
    movq %r9, %r14

    testl %ecx, %ecx
    jz 8f
    xorl %eax, %eax
    leaq 0x18(%r14), %r10
9:
    movl (%r10,%rax,4), %r11d
    movl %r11d, (%r13,%rax,4)
    addq $1, %rax
    cmpl %ecx, %eax
    jb 9b
    leaq (%r13,%rcx,4), %r13
    subl %ecx, %r12d
    movl $0, 0x10(%r14)
8:
    # Clear ids[0] sentinel, ask host for 64 buffer IDs
    movl $0, 0x18(%r14)
    movq %rbx, %rdi
    movl $64, %esi
    leaq 0x18(%r14), %rdx
    callq *0xef8(%rbx)

    cmpl $0, 0x18(%r14)
    jne 10f
    # Host returned 0 / error: do not poison pool; fill caller output with 0
    xorl %eax, %eax
11:
    movl $0, (%r13,%rax,4)
    addq $1, %rax
    cmpl %r12d, %eax
    jb 11b
    jmp 13f

10:
    movl $64, %ecx
    subl %r12d, %ecx
    movl %ecx, 0x10(%r14)
    leaq 0x18(%r14,%rcx,4), %r10
    xorl %eax, %eax
12:
    movl (%r10,%rax,4), %r11d
    movl %r11d, (%r13,%rax,4)
    addq $1, %rax
    cmpl %r12d, %eax
    jb 12b

13:
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbx
    ret

.section .tramp2,"ax",@progbits
.globl dtor_invalidate
# Called from _ZN10GL2EncoderD2Ev at 0xb5464; rdi = self, rax = raw vtable ptr
dtor_invalidate:
    addq $0x10, %rax
    movq %rax, (%rdi)
    leaq slots_base(%rip), %rcx
    movl $8, %edx
1:
    cmpq %rdi, (%rcx)
    jne 2f
    movl $0, 0x10(%rcx)
    movq $0, 0x08(%rcx)
    movq $0, (%rcx)
    jmp 3f
2:
    addq $512, %rcx
    decl %edx
    jnz 1b
3:
    ret
ASM

cat > "$TMP_DIR/trampolines.ld" <<'LD'
SECTIONS {
    . = 0x18fc80;
    .tramp1 : { *(.tramp1) }
    . = 0x18fe80;
    .tramp2 : { *(.tramp2) }
    slots_base = 0x1b3000;
}
LD

as --64 "$TMP_DIR/trampolines.s" -o "$TMP_DIR/trampolines.o"
ld -T "$TMP_DIR/trampolines.ld" "$TMP_DIR/trampolines.o" -o "$TMP_DIR/trampolines.elf"
objcopy -O binary --only-section=.tramp1 "$TMP_DIR/trampolines.elf" "$TMP_DIR/tramp1.bin"
objcopy -O binary --only-section=.tramp2 "$TMP_DIR/trampolines.elf" "$TMP_DIR/tramp2.bin"

T1_LEN=$(stat -c%s "$TMP_DIR/tramp1.bin")
T2_LEN=$(stat -c%s "$TMP_DIR/tramp2.bin")
echo "tramp1 size = $T1_LEN bytes (max 512), tramp2 size = $T2_LEN bytes (max 384)"
[ "$T1_LEN" -le 512 ]
[ "$T2_LEN" -le 384 ]

echo "=== 2. Standalone x86-64 mmap unit test ==="
cat > "$TMP_DIR/test_pool.c" <<'C'
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

typedef void (*gen_fn_t)(void *self, int32_t n, uint32_t *buffers);
typedef void (*dtor_fn_t)(void);

static int g_host_calls = 0;
static int g_last_n = 0;
static uint32_t g_next_id = 100;
static int g_return_zero = 0;
static int g_bad_align_count = 0;

__attribute__((naked)) void mock_host_gen_asm(void *self, int32_t n, uint32_t *buffers);
void mock_host_gen_impl(void *self, int32_t n, uint32_t *buffers, uint64_t entry_rsp) {
    (void)self;
    if ((entry_rsp & 0xfULL) != 8ULL) {
        g_bad_align_count++;
    }
    g_host_calls++;
    g_last_n = n;
    for (int i = 0; i < n; i++) {
        buffers[i] = g_return_zero ? 0 : g_next_id++;
    }
}

__asm__(
    ".globl mock_host_gen_asm\n"
    "mock_host_gen_asm:\n"
    "    movq %rsp, %rcx\n"
    "    jmp mock_host_gen_impl\n"
);

static uint8_t *make_encoder(uint64_t shared_ptr) {
    uint8_t *obj = calloc(1, 0x1000);
    assert(obj != NULL);
    *(uint64_t *)(obj + 0xe20) = shared_ptr;
    *(uint64_t *)(obj + 0xef8) = (uint64_t)(uintptr_t)mock_host_gen_asm;
    return obj;
}

static void call_dtor_trampoline(void *dtor_addr, void *enc, uint64_t raw_vtable) {
    uint64_t out_rdi = 0;
    uint64_t out_rax = 0;
    __asm__ volatile(
        "callq *%4\n"
        : "=D"(out_rdi), "=a"(out_rax)
        : "D"(enc), "a"(raw_vtable), "r"(dtor_addr)
        : "rcx", "rdx", "cc", "memory"
    );
    assert(out_rdi == (uint64_t)(uintptr_t)enc);
    assert(out_rax == raw_vtable + 0x10);
    assert(*(uint64_t *)enc == raw_vtable + 0x10);
}

static uint8_t *read_all(const char *path, size_t *out_len) {
    FILE *f = fopen(path, "rb");
    assert(f != NULL);
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t *buf = malloc((size_t)sz);
    assert(fread(buf, 1, (size_t)sz, f) == (size_t)sz);
    fclose(f);
    *out_len = (size_t)sz;
    return buf;
}

int main(int argc, char **argv) {
    assert(argc == 3);
    size_t t1_len = 0, t2_len = 0;
    uint8_t *t1 = read_all(argv[1], &t1_len);
    uint8_t *t2 = read_all(argv[2], &t2_len);

    uint8_t *base = mmap(NULL, 0x1c0000, PROT_READ | PROT_WRITE | PROT_EXEC,
                         MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    assert(base != MAP_FAILED);
    memset(base, 0, 0x1c0000);
    memcpy(base + 0x18fc80, t1, t1_len);
    memcpy(base + 0x18fe80, t2, t2_len);

    gen_fn_t gen_pool = (gen_fn_t)(base + 0x18fc80);
    void *dtor_tramp = (void *)(base + 0x18fe80);

    uint8_t *e1 = make_encoder(0x11110000ULL);
    uint32_t out[64];

    // 1. n=0 -> 0 host calls
    gen_pool(e1, 0, out);
    assert(g_host_calls == 0);

    // 2. 100 calls with n=1 -> exactly 2 host calls of n=64, 100 unique IDs
    uint32_t seen[200];
    for (int i = 0; i < 100; i++) {
        uint32_t id = 0;
        gen_pool(e1, 1, &id);
        assert(id != 0);
        for (int j = 0; j < i; j++) {
            assert(seen[j] != id);
        }
        seen[i] = id;
    }
    assert(g_host_calls == 2);
    assert(g_last_n == 64);

    // Remaining count should be 128 - 100 = 28.
    // 3. Request n=30 -> drains 28, refills 64, pops 2 -> remaining 62, total host calls = 3
    memset(out, 0, sizeof(out));
    gen_pool(e1, 30, out);
    assert(g_host_calls == 3);
    assert(g_last_n == 64);
    for (int i = 0; i < 30; i++) {
        assert(out[i] != 0);
        for (int j = 0; j < 100; j++) assert(out[i] != seen[j]);
        for (int j = 0; j < i; j++) assert(out[i] != out[j]);
    }

    // 4. n=33 passthrough -> direct host call with n=33, pool still has 62
    gen_pool(e1, 33, out);
    assert(g_host_calls == 4);
    assert(g_last_n == 33);
    // Consuming 62 single IDs should NOT trigger a host call
    for (int i = 0; i < 62; i++) {
        uint32_t id = 0;
        gen_pool(e1, 1, &id);
        assert(id != 0);
    }
    assert(g_host_calls == 4);

    // 5. shared_ptr change resets pool
    gen_pool(e1, 1, out); // refills 64 -> remaining 63, host_calls = 5
    assert(g_host_calls == 5);
    *(uint64_t *)(e1 + 0xe20) = 0x22220000ULL;
    gen_pool(e1, 1, out); // detects shared change -> refills 64, host_calls = 6
    assert(g_host_calls == 6);

    // 6. 9 encoders -> first 8 pooled, 9th falls back to passthrough
    uint8_t *encs[9];
    encs[0] = e1;
    for (int k = 1; k < 9; k++) encs[k] = make_encoder(0x30000000ULL + (uint64_t)k);
    int calls_before = g_host_calls;
    for (int k = 1; k < 8; k++) {
        gen_pool(encs[k], 1, out);
        gen_pool(encs[k], 1, out);
    }
    assert(g_host_calls == calls_before + 7);
    gen_pool(encs[8], 1, out);
    gen_pool(encs[8], 1, out);
    assert(g_host_calls == calls_before + 9); // 9th hit host twice directly

    // 7. ids[0] == 0 error safety -> does not poison pool
    call_dtor_trampoline(dtor_tramp, encs[7], 0x555500ULL);
    g_return_zero = 1;
    out[0] = 0xdeadbeefU;
    out[1] = 0xdeadbeefU;
    gen_pool(encs[7], 2, out);
    assert(out[0] == 0 && out[1] == 0);
    g_return_zero = 0;
    uint32_t ok_id = 0;
    int calls_err = g_host_calls;
    gen_pool(encs[7], 1, &ok_id);
    assert(g_host_calls == calls_err + 1);
    assert(ok_id != 0);

    // 8. dtor_invalidate frees slot and allows clean reuse at exact same encoder address
    uint8_t *reuse = encs[1];
    calls_before = g_host_calls;
    gen_pool(reuse, 1, &ok_id); // pooled, 0 host call
    assert(g_host_calls == calls_before);
    call_dtor_trampoline(dtor_tramp, reuse, 0xabcdef00ULL);
    gen_pool(reuse, 1, &ok_id); // slot was invalidated -> must refill!
    assert(g_host_calls == calls_before + 1);

    assert(g_bad_align_count == 0);
    printf("ALL 8 UNIT TESTS PASSED (host_calls=%d, bad_align=%d)\n",
           g_host_calls, g_bad_align_count);
    return 0;
}
C

gcc -O2 -Wall -Wextra "$TMP_DIR/test_pool.c" -o "$TMP_DIR/test_pool"
"$TMP_DIR/test_pool" "$TMP_DIR/tramp1.bin" "$TMP_DIR/tramp2.bin"

echo "=== 3. Mount vendor17.img and patch libGLESv2_enc.so ==="
mount -t erofs -o ro,loop "$SRC_IMG" "$SRC_MNT"
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"
cp -a "$SRC_MNT/." "$WORK_DIR/"

SO="$WORK_DIR/lib64/libGLESv2_enc.so"
python3 - "$SO" "$TMP_DIR/tramp1.bin" "$TMP_DIR/tramp2.bin" <<'PY'
import struct
import sys

so_path, t1_path, t2_path = sys.argv[1:4]
t1 = open(t1_path, "rb").read()
t2 = open(t2_path, "rb").read()

data = bytearray(open(so_path, "rb").read())

# Verify existing unmap patch at 0xa443a..0xa4470 is intact
unmap_expected = bytes.fromhex(
    "458b471041f6c002744441f6c010753e498b5718498b4f20"
    "80bb130e0000017509488b83480d0000eb0d488b83c80600"
    "00909090909090"
)
if bytes(data[0xa443a:0xa443a+55]) != unmap_expected:
    raise SystemExit("ERROR: expected s_glUnmapBuffer patch missing at 0xa443a")

# Verify hook 1: s_glGenBuffers (0xb5d41..0xb5d52, 18 bytes)
hook1_off = 0xb5d41
hook1_orig = bytes.fromhex("488b83f80e00004889df4989d64189f7ffd0")
if bytes(data[hook1_off:hook1_off+18]) != hook1_orig:
    raise SystemExit(f"Mismatch at hook1 0x{hook1_off:x}: {bytes(data[hook1_off:hook1_off+18]).hex()}")

# mov %rdx, %r14; mov %esi, %r15d; mov %rbx, %rdi; callq 0x18fc80; 4x nop
call1_site = hook1_off + 9
rel1 = 0x18fc80 - (call1_site + 5)
hook1_patch = (
    bytes.fromhex("4989d64189f74889df")
    + b"\xe8" + struct.pack("<i", rel1)
    + b"\x90\x90\x90\x90"
)
assert len(hook1_patch) == 18

# Verify hook 2: _ZN10GL2EncoderD2Ev (0xb5464..0xb546a, 7 bytes)
hook2_off = 0xb5464
hook2_orig = bytes.fromhex("4883c010488907")
if bytes(data[hook2_off:hook2_off+7]) != hook2_orig:
    raise SystemExit(f"Mismatch at hook2 0x{hook2_off:x}: {bytes(data[hook2_off:hook2_off+7]).hex()}")

call2_site = hook2_off
rel2 = 0x18fe80 - (call2_site + 5)
hook2_patch = b"\xe8" + struct.pack("<i", rel2) + b"\x90\x90"
assert len(hook2_patch) == 7

# Verify code cave 0x18fc80..0x190000 is all zero
cave = data[0x18fc80:0x190000]
if any(b != 0 for b in cave):
    raise SystemExit("ERROR: code cave 0x18fc80..0x190000 is not all zero")

# Verify and update PT_LOAD[2] (R E, at ph offset 0xb0) and PT_LOAD[4] (RW, at ph offset 0x120)
ph2_off = 0xb0
t2_type, f2, off2, va2, pa2, fsz2, msz2, al2 = struct.unpack_from("<IIQQQQQQ", data, ph2_off)
assert (t2_type, f2, off2, va2, fsz2, msz2) == (1, 5, 0x98000, 0x98000, 0x0f7c80, 0x0f7c80), (
    t2_type, f2, off2, va2, fsz2, msz2
)
struct.pack_into("<Q", data, ph2_off + 32, 0x0f8000) # p_filesz -> 0x190000 end
struct.pack_into("<Q", data, ph2_off + 40, 0x0f8000) # p_memsz  -> 0x190000 end

ph4_off = 0x120
t4_type, f4, off4, va4, pa4, fsz4, msz4, al4 = struct.unpack_from("<IIQQQQQQ", data, ph4_off)
assert (t4_type, f4, off4, va4, fsz4, msz4) == (1, 6, 0x198000, 0x198000, 0x2e0, 0x01afc0), (
    t4_type, f4, off4, va4, fsz4, msz4
)
struct.pack_into("<Q", data, ph4_off + 40, 0x01c000) # p_memsz -> 0x1b4000 (covers 0x1b3000..0x1b3fff BSS)

# Apply patches
data[hook1_off:hook1_off+18] = hook1_patch
data[hook2_off:hook2_off+7] = hook2_patch
data[0x18fc80:0x18fc80+len(t1)] = t1
data[0x18fe80:0x18fe80+len(t2)] = t2

with open(so_path, "wb") as f:
    f.write(data)
print(f"Patched {so_path} cleanly: hook1=0x{hook1_off:x} rel=0x{rel1:x}, hook2=0x{hook2_off:x} rel=0x{rel2:x}")
PY

echo "=== 4. ELF header & disassembly check ==="
readelf -l "$SO"
objdump -d --start-address=0xb5d3a --stop-address=0xb5d65 "$SO"
objdump -d --start-address=0xb545a --stop-address=0xb5472 "$SO"
objdump -d -b binary -m i386:x86-64 --adjust-vma=0x18fc80 "$TMP_DIR/tramp1.bin"
objdump -d -b binary -m i386:x86-64 --adjust-vma=0x18fe80 "$TMP_DIR/tramp2.bin"

echo "=== 5. Copy SELinux labels & repack EROFS ==="
python3 $SCRIPT_DIR/copy_labels.py "$SRC_MNT" "$WORK_DIR" /vendor

rm -f "$OUT_IMG"
mkfs.erofs -zlz4 -U 8976B859-EC4F-6E49-AAA6-E8261CC30BDD --mount-point=/vendor "$OUT_IMG" "$WORK_DIR" >/dev/null

echo "=== 6. Verify xattrs ==="
mount -t erofs -o ro,loop "$OUT_IMG" "$CHK_MNT"
SRC_XATTR=$(getfattr -d -m - "$SRC_MNT/lib64/libGLESv2_enc.so" 2>/dev/null || true)
CHK_XATTR=$(getfattr -d -m - "$CHK_MNT/lib64/libGLESv2_enc.so" 2>/dev/null || true)
echo "SRC: $SRC_XATTR"
echo "CHK: $CHK_XATTR"
if ! echo "$CHK_XATTR" | grep -q "same_process_hal_file"; then
    echo "ERROR: missing same_process_hal_file xattr on patched libGLESv2_enc.so" >&2
    exit 1
fi

cd /
umount "$CHK_MNT"
umount "$SRC_MNT"

cp -f "$OUT_IMG" "$SRC_IMG"
ls -la "$SRC_IMG"
echo "SUCCESS"
