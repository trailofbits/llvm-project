; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+v8.3a -verify-machineinstrs < %s | FileCheck %s --check-prefixes=CHECK,NONE
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+v8.3a -O0 -verify-machineinstrs < %s | FileCheck %s --check-prefixes=CHECK,NONE
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+v8.3a -verify-machineinstrs -aarch64-authenticated-lr-check-method=load < %s | FileCheck %s --check-prefixes=CHECK,LOAD
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+v8.3a -verify-machineinstrs -aarch64-authenticated-lr-check-method=xpac < %s | FileCheck %s --check-prefixes=CHECK,XPAC
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+v8.3a -verify-machineinstrs -aarch64-authenticated-lr-check-method=xpac-hint < %s | FileCheck %s --check-prefixes=CHECK,HINT
; The emitted sequences must fit the sizes that branch relaxation is given.
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+v8.3a -filetype=obj < %s -o /dev/null
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+v8.3a -filetype=obj -aarch64-authenticated-lr-check-method=xpac < %s -o /dev/null
;
; A check emitted with a tail call uses X16, X17 or X9 after register clearing
; has run. It must leave each register that the mode selects zero for the
; callee.

declare void @callee()
declare void @other()

; Each way of checking the authenticated return address uses a scratch register.
define void @lr_check() #0 {
; CHECK-LABEL: lr_check:
; CHECK-DAG: mov x16, #0
; CHECK-DAG: autiasp
; NONE: b callee
; LOAD: ldr w16, [x30]
; LOAD-NEXT: mov x16, xzr
; LOAD-NEXT: b callee
; XPAC: mov x16, x30
; XPAC-NEXT: xpaci x16
; XPAC-NEXT: cmp x30, x16
; XPAC-NEXT: b.eq
; XPAC-NEXT: brk #0xc470
; XPAC-NEXT: auth_success_{{[0-9]+}}:
; XPAC-NEXT: mov x16, xzr
; XPAC-NEXT: b callee
; HINT: mov x16, x30
; HINT-NEXT: xpaclri
; HINT-NEXT: cmp x30, x16
; HINT-NEXT: b.eq
; HINT-NEXT: brk #0xc470
; HINT-NEXT: auth_success_{{[0-9]+}}:
; HINT-NEXT: mov x16, xzr
; HINT-NEXT: b callee
  call void @other()
  tail call void @callee()
  ret void
}

; A function that did not ask for clearing keeps the ordinary sequence.
define void @lr_check_unprotected() "sign-return-address"="non-leaf" {
; CHECK-LABEL: lr_check_unprotected:
; CHECK: autiasp
; CHECK-NOT: xzr
; CHECK: b callee
  call void @other()
  tail call void @callee()
  ret void
}

; An authenticated tail call defines X16 and X17, so frame lowering does not
; clear them. The branch sequence does, except for the discriminator it reads.
define void @auth_constant(ptr %target) #1 {
; CHECK-LABEL: auth_constant:
; CHECK-NOT: x16
; CHECK-NOT: x17
; CHECK: mov x16, #42
; CHECK-NEXT: mov x17, xzr
; CHECK-NEXT: braa x0, x16
  tail call void %target() [ "ptrauth"(i32 0, i64 42) ]
  ret void
}

define void @auth_zero(ptr %target) #1 {
; CHECK-LABEL: auth_zero:
; CHECK-NOT: x16
; CHECK-NOT: x17
; CHECK: mov x16, xzr
; CHECK-NEXT: mov x17, xzr
; CHECK-NEXT: braaz x0
  tail call void %target() [ "ptrauth"(i32 0, i64 0) ]
  ret void
}

define void @auth_blend(ptr %target, i64 %address) #1 {
; CHECK-LABEL: auth_blend:
; CHECK: mov x16, x1
; CHECK-NEXT: movk x16, #42, lsl #48
; CHECK-NEXT: mov x17, xzr
; CHECK-NEXT: braa x0, x16
  %disc = call i64 @llvm.ptrauth.blend(i64 %address, i64 42)
  tail call void %target() [ "ptrauth"(i32 0, i64 %disc) ]
  ret void
}

; With BTI the target is in X16 and the discriminator in X17. Both are operands
; of the branch.
define void @auth_bti(ptr %target) #1 "branch-target-enforcement" {
; CHECK-LABEL: auth_bti:
; CHECK: mov x17, #42
; CHECK-NEXT: braa x16, x17
  tail call void %target() [ "ptrauth"(i32 0, i64 42) ]
  ret void
}

; The pseudo's definitions count as a use of both registers.
define void @auth_used(ptr %target) "zero-call-used-regs"="used-gpr" {
; CHECK-LABEL: auth_used:
; CHECK: mov x16, xzr
; CHECK-NEXT: mov x17, xzr
; CHECK-NEXT: braaz x0
  tail call void %target() [ "ptrauth"(i32 0, i64 0) ]
  ret void
}

; Neither register carries an argument.
define void @auth_arg(ptr %target) "zero-call-used-regs"="all-gpr-arg" {
; CHECK-LABEL: auth_arg:
; CHECK-NOT: x16
; CHECK-NOT: x17
; CHECK: braaz x0
  tail call void %target() [ "ptrauth"(i32 0, i64 0) ]
  ret void
}

define void @auth_unprotected(ptr %target) {
; CHECK-LABEL: auth_unprotected:
; CHECK: mov x16, #42
; CHECK-NEXT: braa x0, x16
  tail call void %target() [ "ptrauth"(i32 0, i64 42) ]
  ret void
}

; A KCFI check loads the callee's type hash and builds the expected one.
define void @kcfi(ptr %target) #1 !kcfi_type !1 {
; CHECK-LABEL: kcfi:
; CHECK: ldur w16, [x0, #-4]
; CHECK-NEXT: movk w17, #24910
; CHECK-NEXT: movk w17, #188, lsl #16
; CHECK-NEXT: cmp w16, w17
; CHECK-NEXT: b.eq
; CHECK-NEXT: brk #0x8220
; CHECK-NEXT: .Ltmp{{[0-9]+}}:
; CHECK-NEXT: mov x16, xzr
; CHECK-NEXT: mov x17, xzr
; CHECK-NEXT: br x0
  tail call void %target() [ "kcfi"(i32 12345678) ]
  ret void
}

; With the target in X16 the check uses X9 for the loaded hash.
define void @kcfi_bti(ptr %target) #1 "branch-target-enforcement" !kcfi_type !1 {
; CHECK-LABEL: kcfi_bti:
; CHECK: ldur w9, [x16, #-4]
; CHECK: brk #0x8230
; CHECK-NEXT: .Ltmp{{[0-9]+}}:
; CHECK-NEXT: mov x9, xzr
; CHECK-NEXT: mov x17, xzr
; CHECK-NEXT: br x16
  tail call void %target() [ "kcfi"(i32 12345678) ]
  ret void
}

; X9 is an argument register under preserve_nonecc, even when this function
; takes only one argument. X17 is not an argument register.
define preserve_nonecc void @kcfi_bti_all_arg(ptr %target) "branch-target-enforcement" "zero-call-used-regs"="all-gpr-arg" !kcfi_type !1 {
; CHECK-LABEL: kcfi_bti_all_arg:
; CHECK: mov x9, #0
; CHECK: ldur w9, [x16, #-4]
; CHECK: brk #0x8230
; CHECK-NEXT: .Ltmp{{[0-9]+}}:
; CHECK-NEXT: mov x9, xzr
; CHECK-NEXT: br x16
  tail call preserve_nonecc void %target() [ "kcfi"(i32 12345678) ]
  ret void
}

; The used argument modes select X9 only when it carries an incoming argument.
; Under preserve_nonecc the 23rd integer argument arrives in X9.
define preserve_nonecc void @kcfi_bti_used_arg(
    i64, i64, i64, i64, i64, i64, i64, i64, i64, i64, i64,
    i64, i64, i64, i64, i64, i64, i64, i64, i64, i64, i64, ptr %target)
    "branch-target-enforcement" "zero-call-used-regs"="used-gpr-arg" !kcfi_type !1 {
; CHECK-LABEL: kcfi_bti_used_arg:
; CHECK: mov x16, x9
; CHECK: mov x9, #0
; CHECK: ldur w9, [x16, #-4]
; CHECK: brk #0x8230
; CHECK-NEXT: .Ltmp{{[0-9]+}}:
; CHECK-NEXT: mov x9, xzr
; CHECK-NEXT: br x16
  tail call preserve_nonecc void %target() [ "kcfi"(i32 12345678) ]
  ret void
}

define preserve_nonecc void @kcfi_bti_unused_arg(ptr %target) "branch-target-enforcement" "zero-call-used-regs"="used-arg" !kcfi_type !1 {
; CHECK-LABEL: kcfi_bti_unused_arg:
; CHECK: ldur w9, [x16, #-4]
; CHECK: brk #0x8230
; CHECK-NEXT: .Ltmp{{[0-9]+}}:
; CHECK-NEXT: br x16
  tail call preserve_nonecc void %target() [ "kcfi"(i32 12345678) ]
  ret void
}

; The check before an ordinary call is not at an exit.
define void @kcfi_call(ptr %target) #1 !kcfi_type !1 {
; CHECK-LABEL: kcfi_call:
; CHECK: brk #0x8220
; CHECK-NEXT: .Ltmp{{[0-9]+}}:
; CHECK-NEXT: blr x0
  call void %target() [ "kcfi"(i32 12345678) ]
  call void @other()
  ret void
}

define void @kcfi_unprotected(ptr %target) !kcfi_type !1 {
; CHECK-LABEL: kcfi_unprotected:
; CHECK: brk #0x8220
; CHECK-NEXT: .Ltmp{{[0-9]+}}:
; CHECK-NEXT: br x0
  tail call void %target() [ "kcfi"(i32 12345678) ]
  ret void
}

; The check is the first use of its scratch registers, after the used modes
; have computed their selection.
define void @lr_check_used() "sign-return-address"="non-leaf" "zero-call-used-regs"="used-gpr" {
; CHECK-LABEL: lr_check_used:
; CHECK: autiasp
; NONE-NEXT: b callee
; LOAD-NEXT: ldr w16, [x30]
; LOAD-NEXT: mov x16, xzr
; LOAD-NEXT: b callee
; XPAC: auth_success_{{[0-9]+}}:
; XPAC-NEXT: mov x16, xzr
; XPAC-NEXT: b callee
; HINT: auth_success_{{[0-9]+}}:
; HINT-NEXT: mov x16, xzr
; HINT-NEXT: b callee
  call void @other()
  tail call void @callee()
  ret void
}

define void @kcfi_used(ptr %target) "zero-call-used-regs"="used-gpr" !kcfi_type !1 {
; CHECK-LABEL: kcfi_used:
; CHECK: brk #0x8220
; CHECK-NEXT: .Ltmp{{[0-9]+}}:
; CHECK-NEXT: mov x16, xzr
; CHECK-NEXT: mov x17, xzr
; CHECK-NEXT: br x0
  tail call void %target() [ "kcfi"(i32 12345678) ]
  ret void
}

define void @kcfi_bti_used(ptr %target) "branch-target-enforcement" "zero-call-used-regs"="used-gpr" !kcfi_type !1 {
; CHECK-LABEL: kcfi_bti_used:
; CHECK: brk #0x8230
; CHECK-NEXT: .Ltmp{{[0-9]+}}:
; CHECK-NEXT: mov x9, xzr
; CHECK-NEXT: mov x17, xzr
; CHECK-NEXT: br x16
  tail call void %target() [ "kcfi"(i32 12345678) ]
  ret void
}

; Speculative load hardening reserves X16, but its mask is dead at the exit.
define void @auth_reserved_x16(ptr %target) speculative_load_hardening #1 {
; CHECK-LABEL: auth_reserved_x16:
; CHECK: mov sp, x17
; CHECK: mov x16, xzr
; CHECK-NEXT: mov x17, xzr
; CHECK-NEXT: braaz x0
  tail call void %target() [ "ptrauth"(i32 0, i64 0) ]
  ret void
}

; An unrecognized mode means "all", whatever its spelling ends with.
define void @auth_unrecognized(ptr %target) "zero-call-used-regs"="typo-arg" {
; CHECK-LABEL: auth_unrecognized:
; CHECK: mov x16, xzr
; CHECK-NEXT: mov x17, xzr
; CHECK-NEXT: braaz x0
  tail call void %target() [ "ptrauth"(i32 0, i64 0) ]
  ret void
}

declare i64 @llvm.ptrauth.blend(i64, i64)

attributes #0 = { "sign-return-address"="non-leaf" "zero-call-used-regs"="all-gpr" }
attributes #1 = { "zero-call-used-regs"="all-gpr" }

!llvm.module.flags = !{!0}
!0 = !{i32 4, !"kcfi", i32 1}
!1 = !{i32 12345678}
