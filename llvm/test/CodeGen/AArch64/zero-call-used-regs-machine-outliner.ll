; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+v8.3a -verify-machineinstrs -aarch64-authenticated-lr-check-method=load < %s | FileCheck %s --implicit-check-not=OUTLINED_FUNCTION
;
; An outlined body does not carry the register clearing request of the
; functions it came from, and an outlined call separates the clears from the
; exit. Functions with the request are not outlined from. The outliner would
; otherwise share the clears of each pair below.

declare void @callee()
declare void @other()

; CHECK-LABEL: signed_a:
; CHECK: autiasp
; CHECK: ldr w16, [x30]
; CHECK-NEXT: mov x16, xzr
; CHECK-NEXT: b callee
define void @signed_a() #0 {
  call void @other()
  tail call void @callee()
  ret void
}

; CHECK-LABEL: signed_b:
; CHECK: autiasp
; CHECK: ldr w16, [x30]
; CHECK-NEXT: mov x16, xzr
; CHECK-NEXT: b callee
define void @signed_b() #0 {
  call void @other()
  tail call void @callee()
  ret void
}

; CHECK-LABEL: kcfi_a:
; CHECK: brk #0x8220
; CHECK-NEXT: .Ltmp{{[0-9]+}}:
; CHECK-NEXT: mov x16, xzr
; CHECK-NEXT: mov x17, xzr
; CHECK-NEXT: br x0
define void @kcfi_a(ptr %target) #1 !kcfi_type !1 {
  tail call void %target() [ "kcfi"(i32 12345678) ]
  ret void
}

; CHECK-LABEL: kcfi_b:
; CHECK: brk #0x8220
; CHECK-NEXT: .Ltmp{{[0-9]+}}:
; CHECK-NEXT: mov x16, xzr
; CHECK-NEXT: mov x17, xzr
; CHECK-NEXT: br x0
define void @kcfi_b(ptr %target) #1 !kcfi_type !1 {
  tail call void %target() [ "kcfi"(i32 12345678) ]
  ret void
}

attributes #0 = { minsize "sign-return-address"="non-leaf" "zero-call-used-regs"="all-gpr" }
attributes #1 = { minsize "zero-call-used-regs"="all-gpr" }

!llvm.module.flags = !{!0}
!0 = !{i32 4, !"kcfi", i32 1}
!1 = !{i32 12345678}
