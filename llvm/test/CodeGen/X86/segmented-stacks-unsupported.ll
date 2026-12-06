; A split-stack request the target cannot honor is a usage error, not a
; compiler crash.

; RUN: split-file %s %t
; RUN: not llc -mtriple=x86_64-unknown-none-elf -filetype=null %t/plain.ll 2>&1 | FileCheck %s --check-prefix=PLATFORM
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -filetype=null %t/vararg.ll 2>&1 | FileCheck %s --check-prefix=VARARG
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -filetype=null %t/nest.ll 2>&1 | FileCheck %s --check-prefix=NEST
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -filetype=null %t/plain.ll

; PLATFORM: LLVM ERROR: Segmented stacks not supported on this platform.
; PLATFORM-NOT: PLEASE submit a bug report
; VARARG: LLVM ERROR: Segmented stacks do not support vararg functions.
; VARARG-NOT: PLEASE submit a bug report
; NEST: LLVM ERROR: Cannot use segmented stacks with functions that have nested arguments.
; NEST-NOT: PLEASE submit a bug report

;--- plain.ll
declare void @use(ptr)

define i32 @f(i32 %a) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  ret i32 %a
}

;--- vararg.ll
declare void @use(ptr)

define i32 @f(i32 %a, ...) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  ret i32 %a
}

;--- nest.ll
declare void @use(ptr)

define i32 @f(ptr nest %c, i32 %n) "split-stack" {
  %buf = alloca i8, i32 %n
  call void @use(ptr %buf)
  ret i32 %n
}
