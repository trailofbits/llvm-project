; RUN: llc -mtriple=arm64ec-pc-windows-msvc -verify-machineinstrs %s -o %t
; RUN: FileCheck %s < %t
; RUN: FileCheck %s --check-prefix=X64 < %t

; Both ARM64EC thunk conventions pass the destination address in X9.
; The x64 side has four shared integer and floating-point argument slots.
; Check the exclusions separately so they cover the entire function.
define cc 108 void @x64_thunk(ptr %target) "zero-call-used-regs"="all-arg" {
; CHECK-LABEL: x64_thunk:
; CHECK-DAG: movi v3.2d,
; CHECK-DAG: mov x3, #0
; CHECK-DAG: mov x9, #0
; X64-LABEL: x64_thunk:
; X64-NOT: movi v4.2d,
; X64-NOT: mov x5, #0
  ret void
}

; The native side uses AAPCS for the remaining arguments.
define cc 109 void @native_thunk(ptr %target) "zero-call-used-regs"="all-arg" {
; X64-LABEL: native_thunk:
; CHECK-LABEL: native_thunk:
; CHECK-DAG: movi v7.2d,
; CHECK-DAG: mov x7, #0
; CHECK-DAG: mov x9, #0
  ret void
}
