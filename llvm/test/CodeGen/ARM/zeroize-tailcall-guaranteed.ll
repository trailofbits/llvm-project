; RUN: split-file %s %t
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon %t/stack.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=STACK
; RUN: not llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon %t/stack.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=STACK
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon %t/flags.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=FLAGS
; RUN: not llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon %t/flags.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=FLAGS
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs %t/registers.ll -o - | FileCheck %s --check-prefix=REGS
; RUN: llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs %t/registers.ll -o - | FileCheck %s --check-prefix=REGS

; A guaranteed tail call leaves no epilogue to clear the frame or the flags in,
; so both requests are diagnosed. Register clearing alone runs before the jump.

; STACK: error: cannot use guaranteed tail call in a function with the
; STACK-SAME: "zeroize-stack" attribute
; STACK: error: {{.*}}in function swift i32 (i32): ARM stack clearing does not support
; STACK-NOT: LLVM ERROR

; FLAGS: error: {{.*}}in function tail i32 (i32): "zeroize-flags" is not supported by this target or exit protocol
; FLAGS: error: {{.*}}in function swift i32 (i32): "zeroize-flags" is not supported by this target or exit protocol
; FLAGS-NOT: LLVM ERROR

;--- stack.ll
declare tailcc i32 @tail_callee(i32)
declare swifttailcc i32 @swift_callee(i32)

define tailcc i32 @tail(i32 %x) "zeroize-stack"="used" {
  %r = tail call tailcc i32 @tail_callee(i32 %x)
  ret i32 %r
}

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
; REGS-DAG:   r1, #0
; REGS-DAG:   r2, #0
; REGS-DAG:   r3, #0
; REGS-DAG:   r12, #0
; REGS-DAG:   vmov.i32 q0, #0x0
; REGS-DAG:   vmov.i32 q15, #0x0
; REGS:       b tail_callee
  %r = tail call tailcc i32 @tail_callee(i32 %x)
  ret i32 %r
}

define swifttailcc i32 @swift(i32 %x) "zero-call-used-regs"="all" {
; REGS-LABEL: swift:
; REGS-DAG:   r1, #0
; REGS-DAG:   r2, #0
; REGS-DAG:   r3, #0
; REGS-DAG:   r12, #0
; REGS-DAG:   vmov.i32 q0, #0x0
; REGS-DAG:   vmov.i32 q15, #0x0
; REGS:       b swift_callee
  %r = tail call swifttailcc i32 @swift_callee(i32 %x)
  ret i32 %r
}
