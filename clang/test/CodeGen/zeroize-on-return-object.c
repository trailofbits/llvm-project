// REQUIRES: aarch64-registered-target || arm-registered-target || x86-registered-target
// DEFINE: %{compile} = %clang -std=c23 -O2 -Werror=unknown-attributes -mllvm -verify-machineinstrs -c %s
// DEFINE: %{dump} = llvm-objdump -d --no-show-raw-insn --no-print-imm-hex %t.o
// RUN: %if x86-registered-target %{ %{compile} --target=x86_64-linux-gnu -msahf -o %t.o && \
// RUN:   %{dump} | FileCheck %s --check-prefix=X86 %}
// RUN: %if aarch64-registered-target %{ %{compile} --target=aarch64-linux-gnu -o %t.o && \
// RUN:   %{dump} | FileCheck %s --check-prefix=A64 %}
// RUN: %if arm-registered-target %{ %{compile} --target=armv7-linux-gnueabihf -marm -o %t.o && \
// RUN:   %{dump} | FileCheck %s --check-prefix=ARM %}
// RUN: %if arm-registered-target %{ %{compile} --target=armv7-linux-gnueabihf -mthumb -o %t.o && \
// RUN:   %{dump} | FileCheck %s --check-prefix=ARM %}

// Check the emitted instruction encodings in both function bodies after MC
// lowering. The unannotated control writes the same local but has no wipe.
[[clang::zeroize_on_return]] unsigned protected_return(unsigned input) {
  volatile unsigned slot = 42;
  return input;
}

unsigned ordinary_return(unsigned input) {
  volatile unsigned slot = 42;
  return input;
}

// X86-LABEL: <protected_return>:
// X86:      movl $42, [[SLOT:-[0-9]+]](%rsp)
// X86:      movl $0, [[SLOT]](%rsp)
// X86:      xorl %edi, %edi
// X86:      sahf
// X86-NEXT: xchgq %r11, %rax
// X86-NEXT: retq
// X86-LABEL: <ordinary_return>:
// X86:      movl $42, [[CONTROL_SLOT:-[0-9]+]](%rsp)
// X86-NOT:  movl $0, [[CONTROL_SLOT]](%rsp)
// X86-NOT:  sahf
// X86:      retq

// A64-LABEL: <protected_return>:
// A64:      str {{w[0-9]+}}, [sp
// A64:      stp xzr, xzr, [
// A64:      mov x9, {{(xzr|#0)}}
// A64:      msr NZCV, xzr
// A64-NEXT: ret
// A64-LABEL: <ordinary_return>:
// A64:      str {{w[0-9]+}}, [sp
// A64-NOT:  stp xzr, xzr,
// A64-NOT:  msr NZCV,
// A64:      ret

// ARM-LABEL: <protected_return>:
// ARM:      str{{(\.w)?}} {{r[0-9]+}}, [sp
// ARM:      mov{{(s|w|\.w)?}} [[ZERO:r[1-3]]], #0
// ARM:      str{{(\.w)?}} [[ZERO]], [
// ARM:      mov{{(s|w|\.w)?}} [[FLAGS:r[1-3]]], #0
// ARM:      uadd8 [[FLAGS]], [[FLAGS]], [[FLAGS]]
// ARM-NEXT: msr APSR_nzcvq, [[FLAGS]]
// ARM-NEXT: bx lr
// ARM-LABEL: <ordinary_return>:
// ARM:      str{{(\.w)?}} {{r[0-9]+}}, [sp
// ARM-NOT:  uadd8
// ARM-NOT:  msr APSR_nzcvq,
// ARM:      bx lr
