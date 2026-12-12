; RUN: llc -mtriple=aarch64-linux-gnu -O2 -enable-machine-outliner=always \
; RUN:   -verify-machineinstrs < %s | FileCheck %s

; The matching bodies make outlining profitable. The flags-only epilogue must
; remain in the original function, where the final verifier can check the
; architectural state at the return. Register-only functions can still outline.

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

define void @registers0(ptr %dst) #1 {
; CHECK-LABEL: registers0:
; CHECK: {{b(l)?}} OUTLINED_FUNCTION_
  store volatile i32 1, ptr %dst, align 4
  store volatile i32 2, ptr %dst, align 4
  store volatile i32 3, ptr %dst, align 4
  store volatile i32 4, ptr %dst, align 4
  store volatile i32 5, ptr %dst, align 4
  store volatile i32 6, ptr %dst, align 4
  ret void
}

define void @registers1(ptr %dst) #1 {
; CHECK-LABEL: registers1:
; CHECK: {{b(l)?}} OUTLINED_FUNCTION_
  store volatile i32 1, ptr %dst, align 4
  store volatile i32 2, ptr %dst, align 4
  store volatile i32 3, ptr %dst, align 4
  store volatile i32 4, ptr %dst, align 4
  store volatile i32 5, ptr %dst, align 4
  store volatile i32 6, ptr %dst, align 4
  ret void
}

attributes #0 = { minsize noredzone nounwind optsize "zeroize-flags" }
attributes #1 = { minsize noredzone nounwind optsize "zero-call-used-regs"="all-gpr" }
