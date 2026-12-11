; RUN: llc -mtriple=aarch64-linux-gnu -O2 -enable-machine-outliner=always \
; RUN:   -verify-machineinstrs < %s | FileCheck %s

; The matching bodies make outlining profitable. The flags-only epilogue must
; remain in the original function, where the final verifier can check the
; architectural state at the return. Register-only functions can still outline.

@secret = external global [8 x i32]

define void @flags0() #0 {
; CHECK-LABEL: flags0:
; CHECK-NOT: OUTLINED_FUNCTION
; CHECK: msr NZCV, xzr
; CHECK-NEXT: ret
  store volatile <8 x i32> <i32 1, i32 2, i32 3, i32 4, i32 5, i32 6, i32 7, i32 8>,
    ptr @secret, align 4
  ret void
}

define void @flags1() #0 {
; CHECK-LABEL: flags1:
; CHECK-NOT: OUTLINED_FUNCTION
; CHECK: msr NZCV, xzr
; CHECK-NEXT: ret
  store volatile <8 x i32> <i32 1, i32 2, i32 3, i32 4, i32 5, i32 6, i32 7, i32 8>,
    ptr @secret, align 4
  ret void
}

define void @registers0() #1 {
; CHECK-LABEL: registers0:
; CHECK: {{b(l)?}} OUTLINED_FUNCTION_
  store volatile <8 x i32> <i32 1, i32 2, i32 3, i32 4, i32 5, i32 6, i32 7, i32 8>,
    ptr @secret, align 4
  ret void
}

define void @registers1() #1 {
; CHECK-LABEL: registers1:
; CHECK: {{b(l)?}} OUTLINED_FUNCTION_
  store volatile <8 x i32> <i32 1, i32 2, i32 3, i32 4, i32 5, i32 6, i32 7, i32 8>,
    ptr @secret, align 4
  ret void
}

attributes #0 = { minsize noredzone nounwind optsize "zeroize-flags" }
attributes #1 = { minsize noredzone nounwind optsize "zero-call-used-regs"="all-gpr" }
