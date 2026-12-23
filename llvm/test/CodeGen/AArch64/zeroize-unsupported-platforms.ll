; RUN: not llc -mtriple=aarch64-pc-windows-msvc %s -o /dev/null 2>&1 | FileCheck %s
; RUN: not llc -mtriple=arm64-apple-macosx %s -o /dev/null 2>&1 | FileCheck %s
; RUN: not llc -mtriple=arm64e-apple-darwin %s -o /dev/null 2>&1 | FileCheck %s

; Windows and Darwin support register clearing, but stack and flags clearing
; require an ELF target. Check each request independently on an ordinary return.

; CHECK: error: {{.*}}in function clear_stack {{.*}}AArch64 stack clearing does not support this frame, calling convention, or exit
define void @clear_stack() "zeroize-stack"="used" {
  %p = alloca i32, align 4
  store volatile i32 42, ptr %p
  ret void
}

; CHECK: error: {{.*}}in function clear_flags {{.*}}"zeroize-flags" is not supported by this target or exit protocol
define void @clear_flags() "zeroize-flags" {
  ret void
}
