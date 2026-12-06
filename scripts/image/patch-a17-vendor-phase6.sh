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

echo "=== 1. Assemble & link trampolines (direct glGenBuffers_enc=0xc3090) ==="
cat > "$TMP_DIR/trampolines.s" <<'ASM'
.code64

.section .tramp1,"ax",@progbits
.globl gen_buffers_pool
# SysV x86-64: rdi = GL2Encoder* self, esi = GLsizei n, rdx = GLuint* buffers
gen_buffers_pool:
    testl %esi, %esi
    jg 1f
    je .Lret_zero
    jmp glGenBuffers_enc
.Lret_zero:
    ret
1:
    cmpl $32, %esi
    jbe 2f
    jmp glGenBuffers_enc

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
    jmp glGenBuffers_enc

.Lfound:
    movq 0xe20(%rdi), %rax
    cmpq %rax, 0x08(%r9)
    je 6f
    movl $0, 0x10(%r9)
    movq %rax, 0x08(%r9)
6:
    movl 0x10(%r9), %ecx
    cmpl %esi, %ecx
    jb .Lneed_refill

    # Fast path: pop n IDs without spilling callee-saved regs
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
    # Clear ids[0] sentinel, call glGenBuffers_enc(self, 64, &slot->ids[0])
    movl $0, 0x18(%r14)
    movq %rbx, %rdi
    movl $64, %esi
    leaq 0x18(%r14), %rdx
    callq glGenBuffers_enc

    cmpl $0, 0x18(%r14)
    jne 10f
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
    glGenBuffers_enc = 0xc3090;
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

echo "=== 2. Standalone x86-64 mmap unit test (v2: direct 0xc3090, 0xef8==NULL) ==="
cat > "$TMP_DIR/test_pool_v2.c" <<'C'
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

typedef void (*gen_fn_t)(void *self, int32_t n, uint32_t *buffers);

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
    // Leave 0xef8 intentionally NULL (0) to prove we never dereference it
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

    // Place movabs $mock_host_gen_asm, %rax; jmp *%rax at base + 0xc3090
    uint8_t *stub = base + 0xc3090;
    uint64_t target = (uint64_t)(uintptr_t)mock_host_gen_asm;
    stub[0] = 0x48; stub[1] = 0xb8;
    memcpy(stub + 2, &target, 8);
    stub[10] = 0xff; stub[11] = 0xe0;

    memcpy(base + 0x18fc80, t1, t1_len);
    memcpy(base + 0x18fe80, t2, t2_len);

    gen_fn_t gen_pool = (gen_fn_t)(base + 0x18fc80);
    void *dtor_tramp = (void *)(base + 0x18fe80);

    uint8_t *e1 = make_encoder(0x11110000ULL);
    uint32_t out[64];

    // 1. n < 0 passthrough
    gen_pool(e1, -1, out);
    assert(g_host_calls == 1 && g_last_n == -1);

    // 2. n == 0 no-op
    gen_pool(e1, 0, out);
    assert(g_host_calls == 1);

    // 3. 100 calls with n=1 -> 2 host calls of n=64, 100 unique IDs
    uint32_t seen[200];
    for (int i = 0; i < 100; i++) {
        uint32_t id = 0;
        gen_pool(e1, 1, &id);
        assert(id != 0);
        for (int j = 0; j < i; j++) assert(seen[j] != id);
        seen[i] = id;
    }
    assert(g_host_calls == 3 && g_last_n == 64);

    // 4. Partial drain 28 + refill 64 for n=30 -> 62 left
    memset(out, 0, sizeof(out));
    gen_pool(e1, 30, out);
    assert(g_host_calls == 4 && g_last_n == 64);
    for (int i = 0; i < 30; i++) {
        assert(out[i] != 0);
        for (int j = 0; j < 100; j++) assert(out[i] != seen[j]);
        for (int j = 0; j < i; j++) assert(out[i] != out[j]);
    }

    // 5. n=33 passthrough -> direct host call with n=33, 62 left in pool
    gen_pool(e1, 33, out);
    assert(g_host_calls == 5 && g_last_n == 33);
    for (int i = 0; i < 62; i++) {
        uint32_t id = 0;
        gen_pool(e1, 1, &id);
        assert(id != 0);
    }
    assert(g_host_calls == 5);

    // 6. shared_ptr change resets pool
    gen_pool(e1, 1, out);
    assert(g_host_calls == 6);
    *(uint64_t *)(e1 + 0xe20) = 0x22220000ULL;
    gen_pool(e1, 1, out);
    assert(g_host_calls == 7);

    // 7. 9 encoders -> first 8 pooled, 9th passthrough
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
    assert(g_host_calls == calls_before + 9);

    // 8. ids[0]==0 error safety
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
    assert(g_host_calls == calls_err + 1 && ok_id != 0);

    // 9. dtor_invalidate frees slot and allows clean reuse
    uint8_t *reuse = encs[1];
    calls_before = g_host_calls;
    gen_pool(reuse, 1, &ok_id);
    assert(g_host_calls == calls_before);
    call_dtor_trampoline(dtor_tramp, reuse, 0xabcdef00ULL);
    gen_pool(reuse, 1, &ok_id);
    assert(g_host_calls == calls_before + 1);

    assert(g_bad_align_count == 0);
    printf("ALL 9 UNIT TESTS PASSED (host_calls=%d, bad_align=%d)\n",
           g_host_calls, g_bad_align_count);
    return 0;
}
C

gcc -O2 -Wall -Wextra "$TMP_DIR/test_pool_v2.c" -o "$TMP_DIR/test_pool_v2"
"$TMP_DIR/test_pool_v2" "$TMP_DIR/tramp1.bin" "$TMP_DIR/tramp2.bin"

echo "=== 3. Mount vendor17.img and patch libGLESv2_enc.so + libOpenglSystemCommon.so ==="
mount -t erofs -o ro,loop "$SRC_IMG" "$SRC_MNT"
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"
cp -a "$SRC_MNT/." "$WORK_DIR/"

SO_ENC="$WORK_DIR/lib64/libGLESv2_enc.so"
SO_SYS="$WORK_DIR/lib64/libOpenglSystemCommon.so"

python3 - "$SO_ENC" "$SO_SYS" "$TMP_DIR/tramp1.bin" "$TMP_DIR/tramp2.bin" <<'PY'
import struct
import sys

enc_path, sys_path, t1_path, t2_path = sys.argv[1:5]
t1 = open(t1_path, "rb").read()
t2 = open(t2_path, "rb").read()

# --- Patch libGLESv2_enc.so ---
enc = bytearray(open(enc_path, "rb").read())

unmap_expected = bytes.fromhex(
    "458b471041f6c002744441f6c010753e498b5718498b4f20"
    "80bb130e0000017509488b83480d0000eb0d488b83c80600"
    "00909090909090"
)
assert bytes(enc[0xa443a:0xa443a+55]) == unmap_expected, "missing s_glUnmapBuffer patch"

# Verify PT_LOAD[2] and PT_LOAD[4] already expanded
assert struct.unpack_from("<IIQQQQQQ", enc, 0xb0)[:7] == (1, 5, 0x98000, 0x98000, 0x98000, 0xf8000, 0xf8000)
assert struct.unpack_from("<IIQQQQQQ", enc, 0x120)[:7] == (1, 6, 0x198000, 0x198000, 0x198000, 0x2e0, 0x1c000)

# Verify Hook 2 at 0xb5464 intact
assert bytes(enc[0xb5464:0xb546b]) == bytes.fromhex("e817aa0d009090"), "missing dtor hook2"

# Restore dead Hook 1 at 0xb5d41..0xb5d52 back to original bytes
hook1_old = bytes.fromhex("4989d64189f74889dfe8319f0d0090909090")
hook1_orig = bytes.fromhex("488b83f80e00004889df4989d64189f7ffd0")
assert bytes(enc[0xb5d41:0xb5d41+18]) == hook1_old, f"unexpected 0xb5d41: {bytes(enc[0xb5d41:0xb5d41+18]).hex()}"
enc[0xb5d41:0xb5d41+18] = hook1_orig

# Patch real dispatch table assignment at 0xbf384..0xbf38a: leaq 0x3d05(%rip), %rsi -> leaq (0x18fc80)(%rip), %rsi
ctor_off = 0xbf384
ctor_orig = bytes.fromhex("488d35053d0000")
assert bytes(enc[ctor_off:ctor_off+7]) == ctor_orig, f"unexpected 0xbf384: {bytes(enc[ctor_off:ctor_off+7]).hex()}"
rel_ctor = 0x18fc80 - (ctor_off + 7)
enc[ctor_off:ctor_off+7] = bytes.fromhex("488d35") + struct.pack("<i", rel_ctor)

# Replace code cave 0x18fc80..0x190000 cleanly
enc[0x18fc80:0x190000] = b"\x00" * (0x190000 - 0x18fc80)
enc[0x18fc80:0x18fc80+len(t1)] = t1
enc[0x18fe80:0x18fe80+len(t2)] = t2

with open(enc_path, "wb") as f:
    f.write(enc)
print(f"Patched {enc_path}: restored 0xb5d41, hooked 0xbf384 rel=0x{rel_ctor:x} -> 0x18fc80")

# --- Patch libOpenglSystemCommon.so ---
sys_b = bytearray(open(sys_path, "rb").read())
assert len(sys_b) == 924624, f"unexpected libOpenglSystemCommon.so size: {len(sys_b)}"
assert bytes(sys_b[0xdbda6:0xdbdad]) == bytes.fromhex("4881fa00f00700"), f"unexpected 0xdbda6: {bytes(sys_b[0xdbda6:0xdbdad]).hex()}"
sys_b[0xdbda6:0xdbdad] = bytes.fromhex("4881fa00800f00")  # cmp $0xf8000, %rdx (992 KiB)
with open(sys_path, "wb") as f:
    f.write(sys_b)
print(f"Patched {sys_path} at 0xdbda6: 0x7f000 -> 0xf8000 (992 KiB)")
PY

echo "=== 4. Disassembly checks ==="
objdump -d --start-address=0xbf380 --stop-address=0xbf39c "$SO_ENC"
objdump -d --start-address=0xb5d3d --stop-address=0xb5d56 "$SO_ENC"
python3 - "$WORK_DIR" "$TMP_DIR" <<'PY'
import sys
with open(sys.argv[1] + "/lib64/libOpenglSystemCommon.so", "rb") as f:
    b = f.read()
with open(sys.argv[2] + "/p6_t1_slice.bin", "wb") as out:
    out.write(b[0xdbd90:0xdbdc0])
PY
objdump -D -b binary -m i386:x86-64 --adjust-vma=0xdbd90 "$TMP_DIR/p6_t1_slice.bin"

echo "=== 5. Copy SELinux labels & repack EROFS ==="
python3 $SCRIPT_DIR/copy_labels.py "$SRC_MNT" "$WORK_DIR" /vendor

rm -f "$OUT_IMG"
mkfs.erofs -zlz4 -U 8976B859-EC4F-6E49-AAA6-E8261CC30BDD --mount-point=/vendor "$OUT_IMG" "$WORK_DIR" >/dev/null

echo "=== 6. Verify xattrs ==="
mount -t erofs -o ro,loop "$OUT_IMG" "$CHK_MNT"
for rel in lib64/libGLESv2_enc.so lib64/libOpenglSystemCommon.so; do
    CHK_XATTR=$(getfattr -d -m - "$CHK_MNT/$rel" 2>/dev/null || true)
    echo "CHK $rel: $CHK_XATTR"
    if ! echo "$CHK_XATTR" | grep -q "same_process_hal_file"; then
        echo "ERROR: missing same_process_hal_file xattr on $rel" >&2
        exit 1
    fi
done

cd /
umount "$CHK_MNT"
umount "$SRC_MNT"

cp -f "$OUT_IMG" "$SRC_IMG"
ls -la "$SRC_IMG"
echo "SUCCESS"
