; The clearing sequence under subtarget features and hardening modes that the
; other tests do not exercise. In each case the stack is cleared, then the
; registers, then the flags, and nothing but the return (and its own hardening)
; follows the flags clear.

; RUN: split-file %s %t
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs \
; RUN:   %t/common.ll -o - | FileCheck %t/common.ll --check-prefixes=CHECK,DIRECT,PLT
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf,+egpr -verify-machineinstrs \
; RUN:   %t/common.ll -o - | FileCheck %t/common.ll --check-prefixes=CHECK,DIRECT,PLT,EGPR
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf,+retpoline -verify-machineinstrs \
; RUN:   %t/common.ll -o - | FileCheck %t/common.ll --check-prefixes=CHECK,THUNK,PLT
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf,+harden-sls-ret -verify-machineinstrs \
; RUN:   %t/common.ll -o - | FileCheck %t/common.ll --check-prefixes=CHECK,DIRECT,PLT,SLS
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -code-model=large -verify-machineinstrs \
; RUN:   %t/common.ll -o - | FileCheck %t/common.ll --check-prefixes=CHECK,DIRECT,LARGE
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs \
; RUN:   %t/attrs.ll -o - | FileCheck %t/attrs.ll
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf,+shstk -verify-machineinstrs \
; RUN:   %t/cet.ll -o - | FileCheck %t/cet.ll

;--- common.ll

declare void @g(ptr)

; APX adds R16-R31 to the call-used set. The large code model calls through a
; register, which the register clear then covers. SLS hardening puts its trap
; after the return, not between the flags clear and the return.
define i64 @direct(i64 %x) uwtable "zero-call-used-regs"="all-gpr" "zeroize-stack"="used" "zeroize-flags" {
; CHECK-LABEL: direct:
; PLT:        callq g@PLT
; LARGE:      movabsq $g, %rax
; LARGE:      callq *%rax
; CHECK:      movq $0, (%rsp)
; CHECK-NEXT: movq $0, 8(%rsp)
; CHECK-NEXT: movq $0, 16(%rsp)
; CHECK-NEXT: movq $0, 24(%rsp)
; CHECK-NEXT: movq $0, 32(%rsp)
; CHECK-NEXT: addq $40, %rsp
; CHECK-NEXT: .cfi_def_cfa %rsp, 8
; CHECK-NEXT: xorl %ecx, %ecx
; CHECK-NEXT: xorl %edi, %edi
; CHECK-NEXT: xorl %edx, %edx
; CHECK-NEXT: xorl %esi, %esi
; CHECK-NEXT: xorl %r8d, %r8d
; CHECK-NEXT: xorl %r9d, %r9d
; CHECK-NEXT: xorl %r10d, %r10d
; CHECK-NEXT: xorl %r11d, %r11d
; EGPR-NEXT:  xorl %r16d, %r16d
; EGPR-NEXT:  xorl %r17d, %r17d
; EGPR-NEXT:  xorl %r18d, %r18d
; EGPR-NEXT:  xorl %r19d, %r19d
; EGPR-NEXT:  xorl %r20d, %r20d
; EGPR-NEXT:  xorl %r21d, %r21d
; EGPR-NEXT:  xorl %r22d, %r22d
; EGPR-NEXT:  xorl %r23d, %r23d
; EGPR-NEXT:  xorl %r24d, %r24d
; EGPR-NEXT:  xorl %r25d, %r25d
; EGPR-NEXT:  xorl %r26d, %r26d
; EGPR-NEXT:  xorl %r27d, %r27d
; EGPR-NEXT:  xorl %r28d, %r28d
; EGPR-NEXT:  xorl %r29d, %r29d
; EGPR-NEXT:  xorl %r30d, %r30d
; EGPR-NEXT:  xorl %r31d, %r31d
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: testl %eax, %eax
; CHECK-NEXT: sahf
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: retq
; SLS-NEXT:   int3
  %s = alloca [4 x i64]
  store volatile i64 %x, ptr %s
  call void @g(ptr %s)
  %y = load volatile i64, ptr %s
  ret i64 %y
}

; A retpoline passes the call target in R11. The register clear zeroes it
; before the flags clear borrows it as scratch.
define i64 @indirect(ptr %fp, i64 %x) uwtable "zero-call-used-regs"="all-gpr" "zeroize-stack"="used" "zeroize-flags" {
; CHECK-LABEL: indirect:
; DIRECT:     callq *%rax
; THUNK:      movq %rdi, %r11
; THUNK:      callq __llvm_retpoline_r11
; CHECK:      movq $0, (%rsp)
; CHECK:      movq $0, 32(%rsp)
; CHECK-NEXT: addq $40, %rsp
; CHECK:      xorl %ecx, %ecx
; CHECK:      xorl %r11d, %r11d
; CHECK:      xchgq %r11, %rax
; CHECK-NEXT: testl %eax, %eax
; CHECK-NEXT: sahf
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: retq
; SLS-NEXT:   int3
  %s = alloca [4 x i64]
  store volatile i64 %x, ptr %s
  call void %fp(ptr %s)
  %y = load volatile i64, ptr %s
  ret i64 %y
}

;--- attrs.ll

declare void @g(ptr)
declare i32 @setjmp(ptr) returns_twice

; Speculative load hardening merges its predicate state into RSP before the
; epilogue. The clearing sequence follows it and zeroes the state register.
define i64 @slh(i64 %x) uwtable speculative_load_hardening "zero-call-used-regs"="all-gpr" "zeroize-stack"="used" "zeroize-flags" {
; CHECK-LABEL: slh:
; CHECK:      callq g@PLT
; CHECK:      shlq $47, %rcx
; CHECK-NEXT: orq %rcx, %rsp
; CHECK-NEXT: movq 32(%rsp), %rbx
; CHECK-NEXT: .cfi_restore %rbx
; CHECK-NEXT: movq $0, (%rsp)
; CHECK-NEXT: movq $0, 8(%rsp)
; CHECK-NEXT: movq $0, 16(%rsp)
; CHECK-NEXT: movq $0, 24(%rsp)
; CHECK-NEXT: movq $0, 32(%rsp)
; CHECK-NEXT: addq $40, %rsp
; CHECK-NEXT: .cfi_def_cfa %rsp, 8
; CHECK-NEXT: xorl %ecx, %ecx
; CHECK:      xorl %r11d, %r11d
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: testl %eax, %eax
; CHECK-NEXT: sahf
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: retq
  %s = alloca [4 x i64]
  store volatile i64 %x, ptr %s
  call void @g(ptr %s)
  %y = load volatile i64, ptr %s
  ret i64 %y
}

; The canary check runs before the clear. The canary slot at 32(%rsp) is
; erased with the rest of the frame, and RCX, which held the canary, is
; zeroed. The failure path does not return.
define i64 @stack_protector(i64 %x) uwtable sspstrong "zero-call-used-regs"="all-gpr" "zeroize-stack"="used" "zeroize-flags" {
; CHECK-LABEL: stack_protector:
; CHECK:      movq %fs:40, %rcx
; CHECK-NEXT: cmpq 32(%rsp), %rcx
; CHECK-NEXT: jne [[FAIL:\.LBB[0-9_]+]]
; CHECK:      movq $0, (%rsp)
; CHECK-NEXT: movq $0, 8(%rsp)
; CHECK-NEXT: movq $0, 16(%rsp)
; CHECK-NEXT: movq $0, 24(%rsp)
; CHECK-NEXT: movq $0, 32(%rsp)
; CHECK-NEXT: addq $40, %rsp
; CHECK-NEXT: .cfi_def_cfa %rsp, 8
; CHECK-NEXT: xorl %ecx, %ecx
; CHECK:      xorl %r11d, %r11d
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: testl %eax, %eax
; CHECK-NEXT: sahf
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: retq
; CHECK:      [[FAIL]]:
; CHECK:      callq __stack_chk_fail@PLT
  %s = alloca [4 x i64]
  store volatile i64 %x, ptr %s
  call void @g(ptr %s)
  %y = load volatile i64, ptr %s
  ret i64 %y
}

; Patchable entry NOPs stay at the entry and do not disturb the exit.
define i64 @patchable(i64 %x) uwtable "patchable-function-entry"="2" "zero-call-used-regs"="all-gpr" "zeroize-stack"="used" "zeroize-flags" {
; CHECK-LABEL: patchable:
; CHECK:      xchgw %ax, %ax
; CHECK:      movq $0, (%rsp)
; CHECK:      movq $0, 32(%rsp)
; CHECK-NEXT: addq $40, %rsp
; CHECK:      xorl %ecx, %ecx
; CHECK:      xorl %r11d, %r11d
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: testl %eax, %eax
; CHECK-NEXT: sahf
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: retq
  %s = alloca [4 x i64]
  store volatile i64 %x, ptr %s
  call void @g(ptr %s)
  %y = load volatile i64, ptr %s
  ret i64 %y
}

; A returns_twice caller has one ordinary return, cleared like any other.
define i32 @calls_setjmp(ptr %b, i32 %x) uwtable "zero-call-used-regs"="all-gpr" "zeroize-stack"="used" "zeroize-flags" {
; CHECK-LABEL: calls_setjmp:
; CHECK:      callq setjmp@PLT
; CHECK-NEXT: addl 8(%rsp), %eax
; CHECK-NEXT: movq $0, (%rsp)
; CHECK-NEXT: movq $0, 8(%rsp)
; CHECK-NEXT: movq $0, 16(%rsp)
; CHECK-NEXT: addq $24, %rsp
; CHECK-NEXT: .cfi_def_cfa %rsp, 8
; CHECK-NEXT: xorl %ecx, %ecx
; CHECK:      xorl %r11d, %r11d
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: testl %eax, %eax
; CHECK-NEXT: sahf
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: retq
  %s = alloca [4 x i32]
  store volatile i32 %x, ptr %s
  %r = call i32 @setjmp(ptr %b) returns_twice
  %y = load volatile i32, ptr %s
  %z = add i32 %r, %y
  ret i32 %z
}

;--- cet.ll

declare void @g(ptr)

; CET adds ENDBR64 at the entry. The return still uses RET, so the shadow
; stack check sees the unmodified return address.
define i64 @cet(i64 %x) uwtable "zero-call-used-regs"="all-gpr" "zeroize-stack"="used" "zeroize-flags" {
; CHECK-LABEL: cet:
; CHECK:      endbr64
; CHECK:      movq $0, (%rsp)
; CHECK:      movq $0, 32(%rsp)
; CHECK-NEXT: addq $40, %rsp
; CHECK:      xorl %ecx, %ecx
; CHECK:      xorl %r11d, %r11d
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: testl %eax, %eax
; CHECK-NEXT: sahf
; CHECK-NEXT: xchgq %r11, %rax
; CHECK-NEXT: retq
  %s = alloca [4 x i64]
  store volatile i64 %x, ptr %s
  call void @g(ptr %s)
  %y = load volatile i64, ptr %s
  ret i64 %y
}

!llvm.module.flags = !{!0, !1}
!0 = !{i32 8, !"cf-protection-return", i32 1}
!1 = !{i32 8, !"cf-protection-branch", i32 1}
