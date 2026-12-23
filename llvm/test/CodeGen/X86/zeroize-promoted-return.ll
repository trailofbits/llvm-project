; RUN: llc -mtriple=x86_64-linux-gnu -O2 -global-isel=0 -verify-machineinstrs %s -o - | FileCheck %s --check-prefixes=CHECK,DAG
; RUN: llc -mtriple=x86_64-linux-gnu -O2 -global-isel=1 -global-isel-abort=1 -verify-machineinstrs %s -o - | FileCheck %s --check-prefixes=CHECK,GISEL

; The range makes the low 32 bits of the volatile load a valid zero-extended
; result. Bit 32 is still unconstrained. SelectionDAG returns EAX, whereas
; GlobalISel returns AL or AX. Both must write EAX before returning.
; CHECK-LABEL: narrow:
; CHECK: movq (%rdi), %rax
; GISEL: movzbl %al, %eax
; CHECK: andl $7, %eax
; CHECK: retq
define zeroext i3 @narrow(ptr %p) #0 {
  %x = load volatile i64, ptr %p, !range !0
  %r = trunc i64 %x to i3
  ret i3 %r
}

; CHECK-LABEL: narrow9:
; CHECK: movq (%rdi), %rax
; GISEL: movzwl %ax, %eax
; CHECK: andl $511, %eax
; CHECK: retq
define zeroext i9 @narrow9(ptr %p) #0 {
  %x = load volatile i64, ptr %p, !range !0
  %r = trunc i64 %x to i9
  ret i9 %r
}

; Preserve the promoted sign bits through EAX and clear only RAX[63:32].
; CHECK-LABEL: signed3:
; DAG: movl %eax, %eax
; GISEL: movsbl %al, %eax
; CHECK: retq
define signext i3 @signed3(i64 %x) #0 {
  %y = ashr i64 %x, 61
  %r = trunc i64 %y to i3
  ret i3 %r
}

!0 = !{i64 0, i64 8, i64 4294967296, i64 4294967304}
attributes #0 = { "zeroize-flags" "zero-call-used-regs"="all" "zeroize-stack"="used" }
