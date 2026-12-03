; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs < %s | FileCheck %s --check-prefixes=CHECK,ARM
; RUN: llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs < %s | FileCheck %s --check-prefixes=CHECK,THUMB

; A function that calls a returns_twice function still clears its frame, its
; call-used registers and its flags at the return, in that order.

declare i32 @setjmp(ptr) returns_twice
declare void @action(ptr)

define i32 @twice(ptr %env) "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" {
; CHECK-LABEL: twice:
; CHECK:       bl setjmp
; The result is held in a callee-saved register across the second call.
; CHECK-NEXT:  mov r4, r0
; CHECK-NEXT:  mov r0, sp
; CHECK-NEXT:  bl action
; CHECK-NEXT:  mov r0, r4
; The return address and r4 are reloaded before their slots are erased.
; ARM-NEXT:    add r1, sp, #28
; ARM-NEXT:    ldr lr, [r1]
; ARM-NEXT:    add r1, sp, #24
; THUMB-NEXT:  mov r1, sp
; THUMB-NEXT:  adds r1, #28
; THUMB-NEXT:  ldr.w lr, [r1]
; THUMB-NEXT:  mov r1, sp
; THUMB-NEXT:  adds r1, #24
; CHECK-NEXT:  ldr r4, [r1]
; CHECK-NEXT:  mov r1, sp
; ARM-NEXT:    mov r2, #0
; THUMB-NEXT:  movs r2, #0
; CHECK-NEXT:  str r2, [r1]
; CHECK-NEXT:  str r2, [r1, #4]
; CHECK-NEXT:  str r2, [r1, #8]
; CHECK-NEXT:  str r2, [r1, #12]
; CHECK-NEXT:  str r2, [r1, #16]
; CHECK-NEXT:  str r2, [r1, #20]
; CHECK-NEXT:  str r2, [r1, #24]
; CHECK-NEXT:  str r2, [r1, #28]
; ARM-NEXT:    add r1, sp, #32
; THUMB-NEXT:  adds r1, #32
; CHECK-NEXT:  mov sp, r1
; The result stays in r0.
; ARM-NEXT:    mov r1, #0
; ARM-NEXT:    mov r2, #0
; ARM-NEXT:    mov r3, #0
; ARM-NEXT:    mov r12, #0
; THUMB-NEXT:  movs r1, #0
; THUMB-NEXT:  movs r2, #0
; THUMB-NEXT:  movs r3, #0
; THUMB-NEXT:  mov.w r12, #0
; CHECK-NEXT:  vmov.i32 q0, #0x0
; CHECK-NEXT:  vmov.i32 q1, #0x0
; CHECK-NEXT:  vmov.i32 q2, #0x0
; CHECK-NEXT:  vmov.i32 q3, #0x0
; CHECK-NEXT:  vmov.i32 q8, #0x0
; CHECK-NEXT:  vmov.i32 q9, #0x0
; CHECK-NEXT:  vmov.i32 q10, #0x0
; CHECK-NEXT:  vmov.i32 q11, #0x0
; CHECK-NEXT:  vmov.i32 q12, #0x0
; CHECK-NEXT:  vmov.i32 q13, #0x0
; CHECK-NEXT:  vmov.i32 q14, #0x0
; CHECK-NEXT:  vmov.i32 q15, #0x0
; CHECK-NEXT:  uadd8 r1, r1, r1
; CHECK-NEXT:  msr APSR_nzcvq, r1
; CHECK-NEXT:  bx lr
  %words = alloca [6 x i32], align 4
  store volatile i32 7, ptr %words
  %r = call i32 @setjmp(ptr %env) returns_twice
  call void @action(ptr %words)
  ret i32 %r
}
