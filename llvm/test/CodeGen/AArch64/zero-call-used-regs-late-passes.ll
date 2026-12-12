; Each exit reads the registers its clearing sequence wrote, so dead machine
; instruction elimination keeps the clears. That pass does not run after
; prologue/epilogue insertion by default, so it runs on its own here.

; RUN: llc -mtriple=aarch64-unknown-linux-gnu -stop-after=prolog-epilog %s -o - \
; RUN:   | llc -mtriple=aarch64-unknown-linux-gnu -x mir -run-pass=dead-mi-elimination -verify-machineinstrs -o - \
; RUN:   | FileCheck %s

declare i32 @callee(i32)

; CHECK-LABEL: name: ret
; CHECK:      $w0 = ADDWrr
; CHECK-NEXT: $x1 = MOVZXi 0, 0
; CHECK-NEXT: RET_ReallyLR implicit $w0, implicit $x1
define i32 @ret(i32 %a, i32 %b) "zero-call-used-regs"="used" {
  %r = add i32 %a, %b
  ret i32 %r
}

; CHECK-LABEL: name: fp
; CHECK:      $q1 = MOVIv2d_ns 0
; CHECK-NEXT: RET_ReallyLR implicit $d0, implicit $q1
define double @fp(double %a, double %b) "zero-call-used-regs"="used" {
  %r = fadd double %a, %b
  ret double %r
}

; The outgoing argument stays in w0.
; CHECK-LABEL: name: tail
; CHECK:      $w0 = ADDWrr
; CHECK-NEXT: $x1 = MOVZXi 0, 0
; CHECK-NEXT: TCRETURNdi @callee, 0, csr_aarch64_aapcs, implicit $sp, implicit $w0, implicit $x1
define i32 @tail(i32 %a, i32 %b) "zero-call-used-regs"="used-gpr" {
  %x = add i32 %a, %b
  %r = tail call i32 @callee(i32 %x)
  ret i32 %r
}

; CHECK-LABEL: name: flags
; CHECK:      $x1 = MOVZXi 0, 0
; CHECK-NEXT: MSR 55824, $xzr, implicit-def $nzcv, implicit $sp, implicit $w0, implicit $x1
; CHECK-NEXT: RET_ReallyLR implicit $w0, implicit $x1, implicit $nzcv
define i32 @flags(i32 %a, i32 %b) "zero-call-used-regs"="used-gpr" "zeroize-flags" {
  %c = icmp sgt i32 %a, %b
  %r = select i1 %c, i32 %a, i32 %b
  ret i32 %r
}
