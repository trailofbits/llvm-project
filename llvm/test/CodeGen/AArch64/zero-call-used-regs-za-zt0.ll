; RUN: split-file %s %t
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -mattr=+sme2 -verify-machineinstrs \
; RUN:   %t/registers.ll -o - | FileCheck %s
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu -mattr=+sme2 %t/stack.ll \
; RUN:   -o /dev/null 2>&1 | FileCheck %s --check-prefix=STACK
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu -mattr=+sme2 %t/flags.ll \
; RUN:   -o /dev/null 2>&1 | FileCheck %s --check-prefix=FLAGS
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -verify-machineinstrs \
; RUN:   %t/compatible.ll -o - | FileCheck %s --check-prefix=COMPAT
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -mattr=+sme -verify-machineinstrs \
; RUN:   %t/compatible.ll -o - | FileCheck %s --check-prefix=COMPAT-SME

; Register clearing does not select ZA or ZT0. The SME interface determines
; whether ZA stays active across a return.

;--- registers.ll
declare void @llvm.aarch64.sme.zero(i32)
declare void @llvm.aarch64.sme.ldr.zt.p0(i32, ptr)

; The only write to ZA is the function's own, and ZA is off at the return.
define i64 @new_za(i64 %x) "zero-call-used-regs"="all" "aarch64_new_za" {
; CHECK-LABEL: new_za:
; CHECK: smstart za
; CHECK-NEXT: zero {za}
; CHECK-NEXT: smstop za
; CHECK-NOT: zero
; CHECK-NOT: smstart
; CHECK: ret
  call void @llvm.aarch64.sme.zero(i32 255)
  ret i64 %x
}

define ptr @new_zt0(ptr %src) "zero-call-used-regs"="all" "aarch64_new_zt0" {
; CHECK-LABEL: new_zt0:
; CHECK: smstart za
; CHECK-NEXT: ldr zt0, [x{{[0-9]+}}]
; CHECK-NEXT: smstop za
; CHECK-NOT: zero
; CHECK-NOT: smstart
; CHECK: ret
  call void @llvm.aarch64.sme.ldr.zt.p0(i32 0, ptr %src)
  ret ptr %src
}

define ptr @shared_za_new_zt0(ptr %src) "zero-call-used-regs"="all" "aarch64_inout_za" "aarch64_new_zt0" {
; CHECK-LABEL: shared_za_new_zt0:
; CHECK-NOT: smstop za
; CHECK: ldr zt0, [x0]
; CHECK-NOT: smstop za
; CHECK-NOT: zero
; CHECK: ret
  call void @llvm.aarch64.sme.ldr.zt.p0(i32 0, ptr %src)
  ret ptr %src
}

; Shared state is left as the function has it. The general-purpose registers
; are still cleared.
define i64 @in_za(i64 %x) "zero-call-used-regs"="all" "aarch64_in_za" {
; CHECK-LABEL: in_za:
; CHECK-NOT: zero
; CHECK-NOT: smstop
; CHECK: mov x1, #0
; CHECK-NOT: zero
; CHECK-NOT: smstop
; CHECK: ret
  ret i64 %x
}

define i64 @inout_za(i64 %x) "zero-call-used-regs"="all" "aarch64_inout_za" {
; CHECK-LABEL: inout_za:
; CHECK-NOT: zero
; CHECK-NOT: smstop
; CHECK: ret
  ret i64 %x
}

define i64 @out_za(i64 %x) "zero-call-used-regs"="all" "aarch64_out_za" {
; CHECK-LABEL: out_za:
; CHECK-NOT: zero
; CHECK-NOT: smstop
; CHECK: ret
  ret i64 %x
}

define i64 @preserves_za(i64 %x) "zero-call-used-regs"="all" "aarch64_preserves_za" {
; CHECK-LABEL: preserves_za:
; CHECK-NOT: zero
; CHECK-NOT: smstop
; CHECK: ret
  ret i64 %x
}

define i64 @in_zt0(i64 %x) "zero-call-used-regs"="all" "aarch64_in_zt0" {
; CHECK-LABEL: in_zt0:
; CHECK-NOT: zero
; CHECK-NOT: smstop
; CHECK: ret
  ret i64 %x
}

define i64 @inout_zt0(i64 %x) "zero-call-used-regs"="all" "aarch64_inout_zt0" {
; CHECK-LABEL: inout_zt0:
; CHECK-NOT: zero
; CHECK-NOT: smstop
; CHECK: ret
  ret i64 %x
}

; Stack and flags clearing do not support a function with ZA or ZT0 state.
;--- stack.ll
; STACK: error: {{.*}}in function new_za {{.*}}AArch64 stack clearing does not support this frame, calling convention, or exit
; STACK: error: {{.*}}in function inout_za {{.*}}AArch64 stack clearing does not support this frame, calling convention, or exit
; STACK: error: {{.*}}in function in_zt0 {{.*}}AArch64 stack clearing does not support this frame, calling convention, or exit
define void @new_za() "zeroize-stack"="used" "aarch64_new_za" {
  ret void
}

define void @inout_za() "zeroize-stack"="used" "aarch64_inout_za" {
  ret void
}

define void @in_zt0() "zeroize-stack"="used" "aarch64_in_zt0" {
  ret void
}

;--- flags.ll
; FLAGS: error: {{.*}}in function new_za {{.*}}"zeroize-flags" is not supported by this target or exit protocol
; FLAGS: error: {{.*}}in function inout_za {{.*}}"zeroize-flags" is not supported by this target or exit protocol
; FLAGS: error: {{.*}}in function in_zt0 {{.*}}"zeroize-flags" is not supported by this target or exit protocol
define void @new_za() "zeroize-flags" "aarch64_new_za" {
  ret void
}

define void @inout_za() "zeroize-flags" "aarch64_inout_za" {
  ret void
}

define void @in_zt0() "zeroize-flags" "aarch64_in_zt0" {
  ret void
}

; A streaming-compatible function built without SVE and SME cannot name the
; predicate registers, so it clears none. A scalar write clears a whole vector
; register. With SME the predicates are cleared on the streaming path.
;--- compatible.ll
define i64 @compatible(i64 %x) "zero-call-used-regs"="all" "aarch64_pstate_sm_compatible" {
; COMPAT-LABEL: compatible:
; COMPAT-NOT: pfalse
; COMPAT: fmov d0, xzr
; COMPAT-NOT: pfalse
; COMPAT: ret
; COMPAT-SME-LABEL: compatible:
; COMPAT-SME: pfalse p0.b
; COMPAT-SME: fmov d0, xzr
; COMPAT-SME: ret
  ret i64 %x
}
