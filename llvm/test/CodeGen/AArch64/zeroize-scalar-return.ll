; RUN: llc -mtriple=aarch64-linux-gnu -global-isel=0 -verify-machineinstrs %S/../Inputs/zeroize-scalar-return.ll -o - | FileCheck %s
; RUN: llc -mtriple=aarch64-linux-gnu -global-isel=1 -global-isel-abort=1 -verify-machineinstrs %S/../Inputs/zeroize-scalar-return.ll -o - | FileCheck %s
; RUN: llc -mtriple=aarch64-linux-gnu -O0 -verify-machineinstrs -filetype=obj %S/../Inputs/zeroize-scalar-return.ll -o /dev/null

; The scalar writes clear the high bits of V0 and X0.
; CHECK-LABEL: first:
; CHECK: fmov d0, d0
; CHECK-NOT: v0.
; CHECK: ret
; CHECK-LABEL: single:
; CHECK: fmov s0, s0
; CHECK-NOT: v0.
; CHECK: ret
; CHECK-LABEL: low32:
; CHECK: lsr w0, w0, #0
; CHECK-LABEL: low16:
; CHECK: uxth w0, w0
; CHECK-LABEL: low8:
; CHECK: uxtb w0, w0
; CHECK-LABEL: low1:
; CHECK: ubfx w0, w0, #0, #1
; CHECK-LABEL: low17:
; CHECK: ubfx w0, w0, #0, #17
; CHECK-LABEL: low48:
; CHECK: ubfx x0, x0, #0, #48
; CHECK-LABEL: signed16:
; CHECK: sxth w0,
; CHECK-NOT: uxth w0,
; CHECK: lsr w0, w0, #0
; CHECK-LABEL: unsigned8:
; CHECK: uxtb w0, w0
; CHECK-LABEL: undefined:
; CHECK-NOT: fmov s0, s0
; CHECK: ret
; CHECK-LABEL: full:
; CHECK-NOT: w0,
; CHECK: ret
; CHECK-LABEL: registers_only:
; CHECK-NOT: fmov d0, d0
; CHECK: ret
