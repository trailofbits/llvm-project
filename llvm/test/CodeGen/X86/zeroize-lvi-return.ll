; RUN: llc -mtriple=x86_64-linux-gnu -mattr=+sahf,+lvi-cfi -verify-machineinstrs -O0 %s -o - | FileCheck %s
; RUN: llc -mtriple=x86_64-linux-gnu -mattr=+sahf,+lvi-cfi,+lvi-load-hardening -verify-machineinstrs -O2 %s -o - | FileCheck %s
; RUN: llc -mtriple=x86_64-linux-gnu -mattr=+lvi-cfi -verify-machineinstrs -O0 %s -o - | FileCheck %s --check-prefix=BASE
; RUN: llc -mtriple=x86_64-linux-gnu -mattr=+lvi-cfi -verify-machineinstrs -O2 %s -o - | FileCheck %s --check-prefix=BASE

; The popped value is the full incoming address. A live RAX result forces a
; different scratch register. RSP already points at the incoming return slot.
define i64 @preserved(i64 %x) #0 {
; CHECK-LABEL: preserved:
; CHECK: mov{{[ql]}} $0, {{.*}}(%rsp)
; CHECK: sahf
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: {{.*}}fake_use
; CHECK-NEXT: popq %rcx
; CHECK: .cfi_def_cfa %rsp, 0
; CHECK-NEXT: .cfi_register %rip, %rcx
; CHECK-NEXT: lfence
; CHECK-NEXT: jmpq *%rcx
;
; Without SAHF, flags clearing ends with a full-width zero move.
; BASE-LABEL: preserved:
; BASE: addq $1, %r11
; BASE-NEXT: movq $0, %r11
; BASE-NEXT: {{.*}}fake_use
; BASE-NEXT: popq %rcx
; BASE: lfence
; BASE-NEXT: jmpq *%rcx
  %slot = alloca i64
  store volatile i64 %x, ptr %slot
  %y = load volatile i64, ptr %slot
  ret i64 %y
}

define void @no_result() #0 {
; CHECK-LABEL: no_result:
; CHECK: sahf
; CHECK-NEXT: {{.*}}fake_use
; CHECK-NEXT: popq %rax
; CHECK: lfence
; CHECK-NEXT: jmpq *%rax
;
; The zero move is the last write to the register that receives the address.
; BASE-LABEL: no_result:
; BASE: addq $1, %rax
; BASE-NEXT: movq $0, %rax
; BASE-NEXT: {{.*}}fake_use
; BASE-NEXT: popq %rax
; BASE: lfence
; BASE-NEXT: jmpq *%rax
  ret void
}

attributes #0 = { uwtable "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }
