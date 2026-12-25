// REQUIRES: aarch64-registered-target || arm-registered-target || x86-registered-target
// DEFINE: %{compile} = %clang -std=c23 -O2 -Werror=unknown-attributes -mllvm -verify-machineinstrs -c %s
// DEFINE: %{dump} = llvm-objdump -d --no-show-raw-insn --no-print-imm-hex %t.o
// RUN: %if x86-registered-target %{ %{compile} --target=x86_64-linux-gnu -msahf -o %t.o && \
// RUN:   %{dump} | FileCheck %s --check-prefix=X86 --implicit-check-not='{{%([re]?ax|a[lh])($| )}}' %}
// RUN: %if aarch64-registered-target %{ %{compile} --target=aarch64-linux-gnu -o %t.o && \
// RUN:   %{dump} | FileCheck %s --check-prefix=A64 --implicit-check-not='{{[a-z0-9.] [wx]0,}}' %}
// RUN: %if arm-registered-target %{ %{compile} --target=armv7-linux-gnueabihf -marm -o %t.o && \
// RUN:   %{dump} | FileCheck %s --check-prefix=ARM --implicit-check-not='{{[a-z0-9.] r0,}}' %}
// RUN: %if arm-registered-target %{ %{compile} --target=armv7-linux-gnueabihf -mthumb -o %t.o && \
// RUN:   %{dump} | FileCheck %s --check-prefix=ARM --implicit-check-not='{{[a-z0-9.] r0,}}' %}

// Check the emitted instruction encodings in both function bodies after MC
// lowering. The unannotated control writes the same local but has no wipe:
// its whole body is matched line by line, so any added stack, register or
// flags clearing instruction fails the test.
//
// Both functions must still return their argument. On x86 the value moves to
// EAX on entry and is parked in R11 while SAHF loads the cleared flags from AH.
// On AArch64 and ARM it arrives in the return register. The protected function
// writes EAX or W0 back to itself to preserve the 32-bit result and clear the
// upper half of RAX or X0. The implicit checks reject other unmatched writes
// to the return register. The AArch64 captures cannot name w0 or x0.
//
// The protected prologue is matched line by line with its offsets so that the
// clearing store is known to cover the slot: on AArch64 the slot is at sp+12
// and the store writes 16 bytes at sp, on ARM both are the 4 bytes at sp. The
// ARM address and zero registers are spelled out because they must differ.
//
// x10 and r12 are matched because only the register clear writes them. The
// stack and flags clears zero their own scratch registers (x9, r1 and r2)
// even without it.
[[clang::zeroize_on_return]] unsigned protected_return(unsigned input) {
  volatile unsigned slot = 42;
  return input;
}

unsigned ordinary_return(unsigned input) {
  volatile unsigned slot = 42;
  return input;
}

// X86-LABEL: <protected_return>:
// X86-NEXT: movl %edi, %eax
// X86-NEXT: movl $42, [[SLOT:-[0-9]+]](%rsp)
// X86:      movl $0, [[SLOT]](%rsp)
// X86:      movl %eax, %eax
// X86:      xorl %edi, %edi
// X86:      xorl %r11d, %r11d
// X86:      xchgq %r11, %rax
// X86-NEXT: testl %eax, %eax
// X86-NEXT: sahf
// X86-NEXT: xchgq %r11, %rax
// X86-NEXT: retq
// X86-LABEL: <ordinary_return>:
// X86-NEXT: movl %edi, %eax
// X86-NEXT: movl $42, -{{[0-9]+}}(%rsp)
// X86-NEXT: retq

// A64-LABEL: <protected_return>:
// A64-NEXT: sub sp, sp, #16
// A64-NEXT: mov [[VALUE:w[1-9][0-9]*]], #42
// A64-NEXT: str [[VALUE]], [sp, #12]
// A64-NEXT: mov [[BASE:x[1-9][0-9]*]], sp
// A64-NEXT: stp xzr, xzr, {{\[}}[[BASE]]{{\]}}
// A64-NEXT: add [[BASE]], [[BASE]], #16
// A64-NEXT: mov sp, [[BASE]]
// A64:      lsr w0, w0, #0
// A64:      mov x9, {{(xzr|#0)}}
// A64:      mov x10, {{(xzr|#0)}}
// A64:      msr NZCV, xzr
// A64-NEXT: ret
// A64-LABEL: <ordinary_return>:
// A64-NEXT: sub sp, sp, #[[#FRAME:]]
// A64-NEXT: mov [[VALUE:w[1-9][0-9]*]], #42
// A64-NEXT: str [[VALUE]], [sp, #{{[0-9]+}}]
// A64-NEXT: add sp, sp, #[[#FRAME]]
// A64-NEXT: ret

// ARM-LABEL: <protected_return>:
// ARM-NEXT: sub sp, {{(sp, )?}}#4
// ARM-NEXT: mov{{s?}} [[VALUE:r[1-3]]], #42
// ARM-NEXT: str [[VALUE]], [sp]
// ARM-NEXT: mov r1, sp
// ARM-NEXT: mov{{s?}} r2, #0
// ARM-NEXT: str r2, [r1]
// ARM-NEXT: add{{s?}} r1, {{(sp, )?}}#4
// ARM-NEXT: mov sp, r1
// ARM:      mov{{(s|w|\.w)?}} [[FLAGS:r[1-3]]], #0
// ARM:      mov{{(s|w|\.w)?}} r12, #0
// ARM:      uadd8 [[FLAGS]], [[FLAGS]], [[FLAGS]]
// ARM-NEXT: msr APSR_nzcvq, [[FLAGS]]
// ARM-NEXT: bx lr
// ARM-LABEL: <ordinary_return>:
// ARM-NEXT: sub sp, {{(sp, )?}}#4
// ARM-NEXT: mov{{s?}} [[VALUE:r[1-3]]], #42
// ARM-NEXT: str [[VALUE]], [sp]
// ARM-NEXT: add sp, {{(sp, )?}}#4
// ARM-NEXT: bx lr
