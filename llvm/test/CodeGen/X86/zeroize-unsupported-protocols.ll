; Frame protocols, calling conventions and platforms on which X86 cannot clear
; the stack or the flags. Each rejected request is diagnosed. Register clearing
; does not depend on the frame protocol and is still emitted.

; RUN: split-file %s %t
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf %t/rejected.ll \
; RUN:   -o /dev/null 2>&1 | FileCheck %t/rejected.ll
; RUN: not llc -mtriple=x86_64-apple-macosx -mattr=+sahf %t/darwin-rejected.ll \
; RUN:   -o /dev/null 2>&1 | FileCheck %t/darwin-rejected.ll
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs \
; RUN:   %t/accepted.ll -o - | FileCheck %t/accepted.ll
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs \
; RUN:   %t/accepted.ll -o /dev/null 2>&1 | count 0
; RUN: llc -mtriple=x86_64-apple-macosx -mattr=+sahf -verify-machineinstrs \
; RUN:   %t/darwin-accepted.ll -o - | FileCheck %t/darwin-accepted.ll

;--- rejected.ll

declare void @g(ptr)

; CHECK:      error: {{.*}}in function split_stack {{.*}}X86 stack clearing does not support this frame, calling convention, or exit
; CHECK:      warning: {{.*}}in function split_stack {{.*}}"zeroize-stack" is not supported by this target
define void @split_stack() "split-stack" "zeroize-stack"="used" {
  %s = alloca i64
  call void @g(ptr %s)
  ret void
}

; CHECK:      error: {{.*}}in function scs_stack {{.*}}X86 stack clearing does not support this frame, calling convention, or exit
; CHECK:      warning: {{.*}}in function scs_stack {{.*}}"zeroize-stack" is not supported by this target
define void @scs_stack() shadowcallstack "zeroize-stack"="used" {
  %s = alloca i64
  call void @g(ptr %s)
  ret void
}

; CHECK:      error: {{.*}}in function scs_flags {{.*}}"zeroize-flags" is not supported by this target or exit protocol
define void @scs_flags() shadowcallstack "zeroize-flags" {
  %s = alloca i64
  call void @g(ptr %s)
  ret void
}

; CHECK:      error: {{.*}}in function interrupt_stack {{.*}}X86 stack clearing does not support this frame, calling convention, or exit
; CHECK:      warning: {{.*}}in function interrupt_stack {{.*}}"zeroize-stack" is not supported by this target
define x86_intrcc void @interrupt_stack(ptr byval(i64) %frame) "zeroize-stack"="used" {
  %s = alloca i64
  store volatile i64 1, ptr %s
  ret void
}

; CHECK:      error: {{.*}}in function interrupt_flags {{.*}}"zeroize-flags" is not supported by this target or exit protocol
define x86_intrcc void @interrupt_flags(ptr byval(i64) %frame) "zeroize-flags" {
  %s = alloca i64
  store volatile i64 1, ptr %s
  ret void
}

;--- darwin-rejected.ll

declare void @g(ptr)

; CHECK:      error: {{.*}}in function stack {{.*}}X86 stack clearing does not support this frame, calling convention, or exit
; CHECK:      warning: {{.*}}in function stack {{.*}}"zeroize-stack" is not supported by this target
define void @stack() "zeroize-stack"="used" {
  %s = alloca i64
  call void @g(ptr %s)
  ret void
}

; CHECK:      error: {{.*}}in function flags {{.*}}"zeroize-flags" is not supported by this target or exit protocol
define void @flags() "zeroize-flags" {
  %s = alloca i64
  call void @g(ptr %s)
  ret void
}

;--- accepted.ll

declare void @g(ptr)

; A split-stack function returns twice in the text: the body returns to
; __morestack, which returns to the RET after its call. Only the body's return
; is an exit of this function's code, and it carries the clear.
define void @split_stack_flags() nounwind "split-stack" "zeroize-flags" {
; CHECK-LABEL: split_stack_flags:
; CHECK:      callq g@PLT
; CHECK-NEXT: popq %rax
; CHECK-NEXT: xorl %eax, %eax
; CHECK-NEXT: testl %eax, %eax
; CHECK-NEXT: sahf
; CHECK-NEXT: retq
; CHECK:      callq __morestack
; CHECK-NEXT: retq
  %s = alloca i64
  call void @g(ptr %s)
  ret void
}

define void @split_stack_regs() nounwind "split-stack" "zero-call-used-regs"="all-gpr" {
; CHECK-LABEL: split_stack_regs:
; CHECK:      callq g@PLT
; CHECK-NEXT: popq %rax
; CHECK-NEXT: xorl %eax, %eax
; CHECK-NEXT: xorl %ecx, %ecx
; CHECK-NEXT: xorl %edi, %edi
; CHECK-NEXT: xorl %edx, %edx
; CHECK-NEXT: xorl %esi, %esi
; CHECK-NEXT: xorl %r8d, %r8d
; CHECK-NEXT: xorl %r9d, %r9d
; CHECK-NEXT: xorl %r10d, %r10d
; CHECK-NEXT: xorl %r11d, %r11d
; CHECK-NEXT: retq
; CHECK:      callq __morestack
; CHECK-NEXT: retq
  %s = alloca i64
  call void @g(ptr %s)
  ret void
}

define void @scs_regs() nounwind shadowcallstack "zero-call-used-regs"="all-gpr" {
; CHECK-LABEL: scs_regs:
; CHECK:      callq g@PLT
; CHECK-NEXT: popq %rax
; CHECK-NEXT: xorl %eax, %eax
; CHECK-NEXT: xorl %ecx, %ecx
; CHECK:      xorl %r11d, %r11d
; CHECK-NEXT: retq
  %s = alloca i64
  call void @g(ptr %s)
  ret void
}

; An interrupt handler preserves every register, so none is call-used and the
; request selects nothing.
define x86_intrcc void @interrupt_regs(ptr byval(i64) %frame) "zero-call-used-regs"="all-gpr" {
; CHECK-LABEL: interrupt_regs:
; CHECK-NOT:  xor
; CHECK:      iretq
  %s = alloca i64
  store volatile i64 1, ptr %s
  ret void
}

;--- darwin-accepted.ll

declare void @g(ptr)

define i64 @regs(i64 %x) "zero-call-used-regs"="all-gpr" {
; CHECK-LABEL: _regs:
; CHECK:      callq _g
; CHECK:      popq %rbx
; CHECK-NEXT: xorl %ecx, %ecx
; CHECK-NEXT: xorl %edi, %edi
; CHECK-NEXT: xorl %edx, %edx
; CHECK-NEXT: xorl %esi, %esi
; CHECK-NEXT: xorl %r8d, %r8d
; CHECK-NEXT: xorl %r9d, %r9d
; CHECK-NEXT: xorl %r10d, %r10d
; CHECK-NEXT: xorl %r11d, %r11d
; CHECK-NEXT: retq
  %s = alloca i64
  call void @g(ptr %s)
  ret i64 %x
}
