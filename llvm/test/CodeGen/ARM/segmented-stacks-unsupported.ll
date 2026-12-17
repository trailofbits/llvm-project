; Split stacks need Linux or Android and do not support variadic functions.
; Either request is a usage error, not a compiler crash.

; RUN: not llc -mtriple=thumbv7m-none-eabi -filetype=null %s 2>&1 | FileCheck %s --check-prefix=PLATFORM
; RUN: not llc -mtriple=armv7-none-eabi -filetype=null %s 2>&1 | FileCheck %s --check-prefix=PLATFORM
; RUN: sed 's/i32 %a)/i32 %a, ...)/' %s > %t.ll
; RUN: not llc -mtriple=armv7-linux-gnueabihf -filetype=null %t.ll 2>&1 | FileCheck %s --check-prefix=VARARG
; RUN: llc -mtriple=armv7-linux-gnueabihf -filetype=null %s
; RUN: llc -mtriple=thumbv7-linux-androideabi -filetype=null %s
; RUN: llc -mtriple=thumbv6m-linux-gnueabi -filetype=null %s

; PLATFORM: LLVM ERROR: Segmented stacks not supported on this platform.
; PLATFORM-NOT: PLEASE submit a bug report
; VARARG: LLVM ERROR: Segmented stacks do not support vararg functions.
; VARARG-NOT: PLEASE submit a bug report

declare void @use(ptr)

define i32 @f(i32 %a) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  ret i32 %a
}
