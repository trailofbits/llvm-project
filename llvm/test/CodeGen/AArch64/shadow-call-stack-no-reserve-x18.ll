; A function that saves its return address on the shadow call stack needs x18
; reserved. Asking for one without the other is a usage error, not a compiler
; crash. A leaf function saves nothing and needs no reservation.

; RUN: not llc -mtriple=aarch64-unknown-linux-gnu -filetype=null %s 2>&1 | FileCheck %s
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -mattr=+reserve-x18 -filetype=null %s
; A platform that reserves x18 itself needs no option.
; RUN: llc -mtriple=aarch64-linux-android -filetype=null %s
; RUN: llc -mtriple=aarch64-unknown-fuchsia -filetype=null %s
; RUN: sed '/call void @use/d' %s > %t.ll
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -filetype=null %t.ll

; CHECK: LLVM ERROR: Must reserve x18 to use shadow call stack
; CHECK-NOT: PLEASE submit a bug report

declare void @use(ptr)

define i32 @f(i32 %a) shadowcallstack {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  ret i32 %a
}
