; RUN: split-file %s %t
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon %t/stack-tail.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=STACK-TAIL
; RUN: not llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon %t/stack-tail.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=STACK-TAIL
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon %t/stack-swift.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=STACK-SWIFT
; RUN: not llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon %t/stack-swift.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=STACK-SWIFT
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon %t/flags.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=FLAGS
; RUN: not llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon %t/flags.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=FLAGS
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs %t/registers.ll -o - | FileCheck %s --check-prefixes=REGS,REGS-ARM
; RUN: llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs %t/registers.ll -o - | FileCheck %s --check-prefixes=REGS,REGS-THUMB

; A guaranteed tail call leaves no epilogue to clear the frame or the flags in,
; so both requests are diagnosed. Register clearing alone runs before the jump,
; and leaves the argument in r0 for the callee.

; Each convention is compiled alone, so neither can pass on the other's error.
; STACK-TAIL: error: cannot use guaranteed tail call in a function with the
; STACK-TAIL-SAME: "zeroize-stack" attribute
; STACK-TAIL: error: {{.*}}in function tail i32 (i32): ARM stack clearing does not support
; STACK-TAIL-NOT: LLVM ERROR

; STACK-SWIFT: error: cannot use guaranteed tail call in a function with the
; STACK-SWIFT-SAME: "zeroize-stack" attribute
; STACK-SWIFT: error: {{.*}}in function swift i32 (i32): ARM stack clearing does not support
; STACK-SWIFT-NOT: LLVM ERROR

; FLAGS: error: {{.*}}in function tail i32 (i32): "zeroize-flags" is not supported by this target or exit protocol
; FLAGS: error: {{.*}}in function swift i32 (i32): "zeroize-flags" is not supported by this target or exit protocol
; FLAGS-NOT: LLVM ERROR

;--- stack-tail.ll
declare tailcc i32 @tail_callee(i32)

define tailcc i32 @tail(i32 %x) "zeroize-stack"="used" {
  %r = tail call tailcc i32 @tail_callee(i32 %x)
  ret i32 %r
}

;--- stack-swift.ll
declare swifttailcc i32 @swift_callee(i32)

define swifttailcc i32 @swift(i32 %x) "zeroize-stack"="used" {
  %r = tail call swifttailcc i32 @swift_callee(i32 %x)
  ret i32 %r
}

;--- flags.ll
declare tailcc i32 @tail_callee(i32)
declare swifttailcc i32 @swift_callee(i32)

define tailcc i32 @tail(i32 %x) "zeroize-flags" {
  %r = tail call tailcc i32 @tail_callee(i32 %x)
  ret i32 %r
}

define swifttailcc i32 @swift(i32 %x) "zeroize-flags" {
  %r = tail call swifttailcc i32 @swift_callee(i32 %x)
  ret i32 %r
}

;--- registers.ll
declare tailcc i32 @tail_callee(i32)
declare swifttailcc i32 @swift_callee(i32)

define tailcc i32 @tail(i32 %x) "zero-call-used-regs"="all" {
; REGS-LABEL: tail:
; REGS-NOT:         r0
; REGS:             vmov.i32 q0, #0x0
; REGS-ARM-NEXT:    mov r1, #0
; REGS-THUMB-NEXT:  movs r1, #0
; REGS-NEXT:        vmov.i32 q1, #0x0
; REGS-ARM-NEXT:    mov r2, #0
; REGS-THUMB-NEXT:  movs r2, #0
; REGS-NEXT:        vmov.i32 q2, #0x0
; REGS-ARM-NEXT:    mov r3, #0
; REGS-THUMB-NEXT:  movs r3, #0
; REGS-NEXT:        vmov.i32 q3, #0x0
; REGS-ARM-NEXT:    mov r12, #0
; REGS-THUMB-NEXT:  mov.w r12, #0
; REGS-NEXT:        vmov.i32 q8, #0x0
; REGS-NEXT:        vmov.i32 q9, #0x0
; REGS-NEXT:        vmov.i32 q10, #0x0
; REGS-NEXT:        vmov.i32 q11, #0x0
; REGS-NEXT:        vmov.i32 q12, #0x0
; REGS-NEXT:        vmov.i32 q13, #0x0
; REGS-NEXT:        vmov.i32 q14, #0x0
; REGS-NEXT:        vmov.i32 q15, #0x0
; REGS-NEXT:        b tail_callee
  %r = tail call tailcc i32 @tail_callee(i32 %x)
  ret i32 %r
}

define swifttailcc i32 @swift(i32 %x) "zero-call-used-regs"="all" {
; r10 is call-used under this convention.
; REGS-LABEL: swift:
; REGS-NOT:         r0
; REGS:             vmov.i32 q0, #0x0
; REGS-ARM-NEXT:    mov r1, #0
; REGS-THUMB-NEXT:  movs r1, #0
; REGS-NEXT:        vmov.i32 q1, #0x0
; REGS-ARM-NEXT:    mov r2, #0
; REGS-THUMB-NEXT:  movs r2, #0
; REGS-NEXT:        vmov.i32 q2, #0x0
; REGS-ARM-NEXT:    mov r3, #0
; REGS-THUMB-NEXT:  movs r3, #0
; REGS-NEXT:        vmov.i32 q3, #0x0
; REGS-ARM-NEXT:    mov r10, #0
; REGS-THUMB-NEXT:  mov.w r10, #0
; REGS-NEXT:        vmov.i32 q8, #0x0
; REGS-ARM-NEXT:    mov r12, #0
; REGS-THUMB-NEXT:  mov.w r12, #0
; REGS-NEXT:        vmov.i32 q9, #0x0
; REGS-NEXT:        vmov.i32 q10, #0x0
; REGS-NEXT:        vmov.i32 q11, #0x0
; REGS-NEXT:        vmov.i32 q12, #0x0
; REGS-NEXT:        vmov.i32 q13, #0x0
; REGS-NEXT:        vmov.i32 q14, #0x0
; REGS-NEXT:        vmov.i32 q15, #0x0
; REGS-NEXT:        b swift_callee
  %r = tail call swifttailcc i32 @swift_callee(i32 %x)
  ret i32 %r
}
