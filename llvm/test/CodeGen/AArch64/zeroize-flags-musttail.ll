; RUN: not llc -mtriple=aarch64-unknown-linux-gnu %s -o /dev/null 2>&1 | FileCheck %s
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu -O0 %s -o /dev/null 2>&1 | FileCheck %s
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu -fast-isel -O0 %s -o /dev/null 2>&1 | FileCheck %s
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu -global-isel -global-isel-abort=1 %s -o /dev/null 2>&1 | FileCheck %s

; A function that clears its flags returns through its own epilogue, so it
; cannot make the tail call that musttail requires. Every instruction selector
; reports that once and does not reach the generic fatal error.

declare i64 @callee(i64)

; CHECK-NOT: LLVM ERROR
; CHECK: error: {{.*}}in function flags_musttail {{.*}}AArch64 stack or flags clearing does not support musttail
; CHECK-NOT: error:
define i64 @flags_musttail(i64 %x) "zeroize-flags" {
  %r = musttail call i64 @callee(i64 %x)
  ret i64 %r
}
