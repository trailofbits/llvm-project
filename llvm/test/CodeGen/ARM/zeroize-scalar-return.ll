; RUN: llc -mtriple=armv7-linux-gnueabihf -verify-machineinstrs %S/../Inputs/zeroize-scalar-return.ll -o - | FileCheck %s --check-prefixes=CHECK,VFP
; RUN: llc -mtriple=thumbv6m-none-eabi -verify-machineinstrs %S/../Inputs/zeroize-scalar-return.ll -o - | FileCheck %s
; RUN: llc -mtriple=thumbv7m-none-eabi -verify-machineinstrs %S/../Inputs/zeroize-scalar-return.ll -o - | FileCheck %s

; With hard float, keep D0 or S0 while clearing its disjoint siblings.
; VFP-LABEL: first:
; VFP: vmov.i32 d1, #0x0
; VFP-NOT: vmov s1,
; VFP-LABEL: single:
; VFP: vmov.i32 d1, #0x0
; VFP: vmov s1, r0
; CHECK-LABEL: low16:
; CHECK: uxth r0, r0
; CHECK-LABEL: low8:
; CHECK: uxtb r0, r0
; CHECK-LABEL: low1:
; CHECK: lsl{{s?}} r0, r0, #31
; CHECK: lsr{{s?}} r0, r0, #31
; CHECK-LABEL: low17:
; CHECK: lsl{{s?}} r0, r0, #15
; CHECK: lsr{{s?}} r0, r0, #15
; CHECK-LABEL: signed16:
; CHECK: sxth r0,
; CHECK-NOT: uxth r0,
; CHECK-LABEL: unsigned8:
; CHECK: uxtb r0,
; CHECK-LABEL: full:
; CHECK-NOT: uxth r0,
; CHECK-NOT: uxtb r0,
; CHECK: bx lr
