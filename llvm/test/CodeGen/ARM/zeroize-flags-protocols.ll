; RUN: split-file %s %t
; RUN: not llc -mtriple=armv7-none-eabi %t/interrupt.ll -o /dev/null 2>&1 | FileCheck %s
; RUN: not llc -mtriple=armv7-none-eabi %t/cleanup.ll -o /dev/null 2>&1 | FileCheck %s
; RUN: not llc -mtriple=thumbv7-none-eabi -mattr=-dsp %t/ordinary.ll -o /dev/null 2>&1 | FileCheck %s
; RUN: not llc -mtriple=armv7-none-eabi %t/musttail.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=TAIL
; RUN: not llc -mtriple=armv7-none-eabi -O0 %t/musttail.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=TAIL
; RUN: not llc -mtriple=armv7-linux-gnueabihf -global-isel -global-isel-abort=1 \
; RUN:   %t/musttail.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=TAIL
; RUN: not llc -mtriple=armv7-linux-gnueabihf -global-isel -global-isel-abort=0 \
; RUN:   %t/musttail-i64.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=TAIL
; RUN: not llc -mtriple=thumbv7-none-eabi %t/musttail.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=TAIL
; RUN: not llc -mtriple=thumbv6m-none-eabi %t/musttail.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=TAIL
; CHECK: error: {{.*}}"zeroize-flags" is not supported by this target or exit protocol
; TAIL-NOT: LLVM ERROR
; TAIL: error: {{.*}}in function mandatory {{.*}}ARM stack or flags clearing does not support musttail
; TAIL-NOT: LLVM ERROR
; TAIL-NOT: ARM stack or flags clearing does not support musttail

;--- interrupt.ll
define arm_aapcscc void @irq() "interrupt"="IRQ" "zeroize-flags" { ret void }
;--- cleanup.ll
declare void @_Unwind_Resume(ptr)
define void @cleanup(ptr %exn) "zeroize-flags" {
  call void @_Unwind_Resume(ptr %exn)
  unreachable
}
;--- ordinary.ll
define void @ordinary() "zeroize-flags" { ret void }
;--- musttail.ll
declare i32 @callee(i32)
define i32 @mandatory(i32 %x) "zeroize-flags" {
  %r = musttail call i32 @callee(i32 %x)
  ret i32 %r
}

;--- musttail-i64.ll
; ARM GlobalISel falls back to SelectionDAG for i64 arguments.
declare i64 @callee(i64)
define i64 @mandatory(i64 %x) "zeroize-flags" {
  %r = musttail call i64 @callee(i64 %x)
  ret i64 %r
}
