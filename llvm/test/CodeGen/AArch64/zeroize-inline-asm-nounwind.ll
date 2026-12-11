; RUN: llc -mtriple=aarch64-linux-gnu -global-isel -global-isel-abort=1 \
; RUN:   -verify-machineinstrs < %s | FileCheck %s

; The call site guarantees that assembly will return normally even when its
; template permits unwinding in other call sites.
; CHECK-LABEL: nounwind_asm:
; CHECK: msr NZCV, xzr
; CHECK-NEXT: ret

define void @nounwind_asm() "zeroize-flags" {
  call void asm sideeffect unwind "", ""() nounwind
  ret void
}
