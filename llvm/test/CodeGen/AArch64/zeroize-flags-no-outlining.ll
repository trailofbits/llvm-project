; RUN: llc -mtriple=aarch64-linux-gnu -O2 -enable-machine-outliner=always \
; RUN:   -verify-machineinstrs < %s | FileCheck %s

; The flags-only epilogue must remain in the original function so the final
; verifier can check NZCV at the return. Use different constants for the
; ordinary pair so the outliner cannot share the stores across all four
; functions and leave the flags clear in place even without the fix.

define void @flags0(ptr %dst) #0 {
; CHECK-LABEL: flags0:
; CHECK-NOT: OUTLINED_FUNCTION
; CHECK: msr NZCV, xzr
; CHECK-NEXT: ret
  store volatile i32 1, ptr %dst, align 4
  store volatile i32 2, ptr %dst, align 4
  store volatile i32 3, ptr %dst, align 4
  store volatile i32 4, ptr %dst, align 4
  store volatile i32 5, ptr %dst, align 4
  store volatile i32 6, ptr %dst, align 4
  ret void
}

define void @flags1(ptr %dst) #0 {
; CHECK-LABEL: flags1:
; CHECK-NOT: OUTLINED_FUNCTION
; CHECK: msr NZCV, xzr
; CHECK-NEXT: ret
  store volatile i32 1, ptr %dst, align 4
  store volatile i32 2, ptr %dst, align 4
  store volatile i32 3, ptr %dst, align 4
  store volatile i32 4, ptr %dst, align 4
  store volatile i32 5, ptr %dst, align 4
  store volatile i32 6, ptr %dst, align 4
  ret void
}

define void @ordinary0(ptr %dst) #1 {
; CHECK-LABEL: ordinary0:
; CHECK: {{b(l)?}} OUTLINED_FUNCTION_
  store volatile i32 11, ptr %dst, align 4
  store volatile i32 12, ptr %dst, align 4
  store volatile i32 13, ptr %dst, align 4
  store volatile i32 14, ptr %dst, align 4
  store volatile i32 15, ptr %dst, align 4
  store volatile i32 16, ptr %dst, align 4
  ret void
}

define void @ordinary1(ptr %dst) #1 {
; CHECK-LABEL: ordinary1:
; CHECK: {{b(l)?}} OUTLINED_FUNCTION_
  store volatile i32 11, ptr %dst, align 4
  store volatile i32 12, ptr %dst, align 4
  store volatile i32 13, ptr %dst, align 4
  store volatile i32 14, ptr %dst, align 4
  store volatile i32 15, ptr %dst, align 4
  store volatile i32 16, ptr %dst, align 4
  ret void
}

attributes #0 = { minsize noredzone nounwind optsize "zeroize-flags" }
attributes #1 = { minsize noredzone nounwind optsize }
