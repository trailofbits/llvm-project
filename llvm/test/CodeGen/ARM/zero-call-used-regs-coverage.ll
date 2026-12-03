; The registers "all" selects follow the function's own target features, and
; every selected register is cleared or the request is diagnosed.

; RUN: llc -mtriple=armv7-none-eabi -mattr=-fpregs -verify-machineinstrs %s -o %t.core.s
; RUN: FileCheck %s --check-prefixes=CHECK,CORE < %t.core.s
; RUN: FileCheck %s --check-prefix=NO-FP < %t.core.s
; RUN: llc -mtriple=armv7-none-eabihf -mattr=+vfp3,-neon,-d32 -verify-machineinstrs %s -o %t.d16.s
; RUN: FileCheck %s --check-prefixes=CHECK,CORE,D16 < %t.d16.s
; RUN: FileCheck %s --check-prefix=NO-SAVED < %t.d16.s
; RUN: FileCheck %s --check-prefix=NO-HIGH < %t.d16.s
; RUN: llc -mtriple=armv7-none-eabihf -mattr=+vfp3,-neon -verify-machineinstrs %s -o %t.d32.s
; RUN: FileCheck %s --check-prefixes=CHECK,CORE,D16,D32 < %t.d32.s
; RUN: FileCheck %s --check-prefix=NO-SAVED < %t.d32.s
; RUN: llc -mtriple=armv7-none-eabihf -mattr=+neon -verify-machineinstrs %s -o %t.neon.s
; RUN: FileCheck %s --check-prefixes=CHECK,CORE,NEON < %t.neon.s
; RUN: FileCheck %s --check-prefix=NO-SAVED < %t.neon.s
; RUN: llc -mtriple=thumbv8.1m.main-none-eabihf -mattr=+mve -verify-machineinstrs %s -o - \
; RUN:   | FileCheck %s --check-prefixes=CHECK,MVE
; RUN: not llc -mtriple=thumbv6m-none-eabi -mattr=+vfp2 %s -o /dev/null 2>&1 \
; RUN:   | FileCheck %s --check-prefix=THUMB1

; The clears are matched in any order, so what must be absent is checked in a
; second pass: a NOT cannot see inside a DAG block.
; NO-FP-LABEL: all:
; NO-FP-NOT:   vmov
; NO-FP:       bx lr
; D8 to D15, which are also Q4 to Q7, are callee-saved.
; NO-SAVED-LABEL: all:
; NO-SAVED-NOT:   vmov d{{[89]|1[0-5]}},
; NO-SAVED-NOT:   vmov.i32 q{{[4-7]}},
; NO-SAVED:       bx lr
; NO-HIGH-LABEL: all:
; NO-HIGH-NOT:   vmov d{{1[6-9]|[23][0-9]}},
; NO-HIGH:       bx lr

; Thumb-1 cannot clear the floating-point registers this target has.
; THUMB1: error: {{.*}}in function all {{.*}}"zero-call-used-regs" is not supported by this target

; CHECK-LABEL: all:
; CORE-DAG: mov r0, #0
; CORE-DAG: mov r1, #0
; CORE-DAG: mov r2, #0
; CORE-DAG: mov r3, #0
; CORE-DAG: mov r12, #0

; Without NEON a double-precision register is written from a zeroed core
; register.
; D16-DAG: vmov d0, r0, r0
; D16-DAG: vmov d1, r0, r0
; D16-DAG: vmov d2, r0, r0
; D16-DAG: vmov d3, r0, r0
; D16-DAG: vmov d4, r0, r0
; D16-DAG: vmov d5, r0, r0
; D16-DAG: vmov d6, r0, r0
; D16-DAG: vmov d7, r0, r0
; D32-DAG: vmov d16, r0, r0
; D32-DAG: vmov d17, r0, r0
; D32-DAG: vmov d18, r0, r0
; D32-DAG: vmov d19, r0, r0
; D32-DAG: vmov d20, r0, r0
; D32-DAG: vmov d21, r0, r0
; D32-DAG: vmov d22, r0, r0
; D32-DAG: vmov d23, r0, r0
; D32-DAG: vmov d24, r0, r0
; D32-DAG: vmov d25, r0, r0
; D32-DAG: vmov d26, r0, r0
; D32-DAG: vmov d27, r0, r0
; D32-DAG: vmov d28, r0, r0
; D32-DAG: vmov d29, r0, r0
; D32-DAG: vmov d30, r0, r0
; D32-DAG: vmov d31, r0, r0

; NEON-DAG: vmov.i32 q0, #0x0
; NEON-DAG: vmov.i32 q1, #0x0
; NEON-DAG: vmov.i32 q2, #0x0
; NEON-DAG: vmov.i32 q3, #0x0
; NEON-DAG: vmov.i32 q8, #0x0
; NEON-DAG: vmov.i32 q9, #0x0
; NEON-DAG: vmov.i32 q10, #0x0
; NEON-DAG: vmov.i32 q11, #0x0
; NEON-DAG: vmov.i32 q12, #0x0
; NEON-DAG: vmov.i32 q13, #0x0
; NEON-DAG: vmov.i32 q14, #0x0
; NEON-DAG: vmov.i32 q15, #0x0

; MVE has Q0 to Q7 only, and adds VPR.
; MVE:      movs r0, #0
; MVE-NEXT: movs r1, #0
; MVE-NEXT: movs r2, #0
; MVE-NEXT: movs r3, #0
; MVE-NEXT: mov.w r12, #0
; MVE-NEXT: vmov.i32 q0, #0x0
; MVE-NEXT: vmov.i32 q1, #0x0
; MVE-NEXT: vmov.i32 q2, #0x0
; MVE-NEXT: vmov.i32 q3, #0x0
; MVE-NEXT: vmsr vpr, r0
; MVE-NEXT: bx lr

; CORE: bx lr
define void @all() "zero-call-used-regs"="all" {
  ret void
}
