; RUN: llc -mtriple=aarch64-pc-windows-msvc -mattr=+sme -verify-machineinstrs < %s \
; RUN:   | FileCheck %s
; RUN: llc -mtriple=aarch64-pc-windows-msvc -mattr=+sme -filetype=obj < %s -o %t.o
; RUN: llvm-readobj --unwind %t.o | FileCheck %s --check-prefix=UNWIND

declare void @g(ptr) "aarch64_pstate_sm_compatible"

; Both paths enter the same recorded epilogue with the frame still intact.
define ptr @streaming_win(ptr %p) "aarch64_pstate_sm_compatible" "zero-call-used-regs"="all" {
; CHECK-LABEL: streaming_win:
; CHECK:       mrs x[[MODE:[0-9]+]], SVCR
; CHECK-NEXT:  tbz w[[MODE]], #0, [[EPILOGUE:\.LBB[0-9_]+]]
; CHECK:       pfalse p0.b
; CHECK:       [[EPILOGUE]]:
; CHECK-NEXT:  .seh_startepilogue
; CHECK:       mov x[[MODE]], #0
; CHECK:       .seh_endepilogue
; CHECK-NEXT:  ret
; UNWIND:      Function: streaming_win
; UNWIND:      EpiloguePacked: Yes
; UNWIND:      Epilogue [
; UNWIND-COUNT-41: 0xe3 {{.*}} nop
; UNWIND-NEXT:    0xe4 {{.*}} end
  %s = alloca i64
  call void @g(ptr %s)
  ret ptr %p
}
