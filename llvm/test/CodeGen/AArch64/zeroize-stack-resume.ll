; RUN: llc -mtriple=aarch64-unknown-linux-gnu -verify-machineinstrs < %s | FileCheck %s
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -verify-machineinstrs -filetype=obj < %s -o %t
; RUN: llvm-dwarfdump --eh-frame %t | FileCheck %s --check-prefix=CFI
; RUN: llvm-readobj -r %t | FileCheck %s --check-prefix=RELOC
; A symbol of the module cannot claim the continuation's name.
; RUN: cat %s > %t-name.ll
; RUN: echo '@.Lzeroize_resume_0 = internal global i32 1' >> %t-name.ll
; RUN: echo 'define ptr @user() { ret ptr @.Lzeroize_resume_0 }' >> %t-name.ll
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -verify-machineinstrs %t-name.ll -o /dev/null
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -filetype=obj %t-name.ll -o /dev/null
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -mattr=+sve -verify-machineinstrs < %s | FileCheck %s
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -mattr=+sme -verify-machineinstrs < %s | FileCheck %s
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu -mattr=+sme -force-streaming-compatible < %s -o /dev/null 2>&1 | FileCheck %s --check-prefix=REJECT
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu -basic-block-sections=all < %s -o /dev/null 2>&1 | FileCheck %s --check-prefix=REJECT
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu -basic-block-sections=all -filetype=obj < %s -o /dev/null 2>&1 | FileCheck %s --check-prefix=REJECT --implicit-check-not='Undefined temporary symbol'
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu_ilp32 < %s -o /dev/null 2>&1 | FileCheck %s --check-prefix=REJECT
; RUN: not llc -mtriple=aarch64_be-unknown-linux-gnu_ilp32 < %s -o /dev/null 2>&1 | FileCheck %s --check-prefix=REJECT
; RUN: sed 's/^attributes #0 = { /&"guarded-control-stack" /' %s > %t-gcs.ll
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu %t-gcs.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=REJECT
; RUN: cat %s > %t-gcs-module.ll
; RUN: echo '!llvm.module.flags = !{!0}' >> %t-gcs-module.ll
; RUN: echo '!0 = !{i32 8, !"guarded-control-stack", i32 2}' >> %t-gcs-module.ll
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu %t-gcs-module.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=REJECT
; RUN: sed 's/__gxx_personality_v0/custom_personality/g' %s > %t-unknown.ll
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu %t-unknown.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=REJECT
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -save-temp-labels -stop-before=prolog-epilog %s -o %t-before.mir
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu -mattr=+reserve-x1 -start-before=prolog-epilog %t-before.mir -o /dev/null 2>&1 | FileCheck %s --check-prefix=REJECT
; A trap must be the only non-meta instruction after the resume.
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -trap-unreachable -save-temp-labels -stop-before=prolog-epilog %s -o %t-trap.mir
; RUN: sed 's/BRK 1/HINT 0/' %t-trap.mir > %t-continuation.mir
; RUN: not llc -start-before=prolog-epilog %t-continuation.mir -o /dev/null 2>&1 | FileCheck %s --check-prefix=REJECT
; RUN: sed '/BRK 1/p' %t-trap.mir > %t-duplicate.mir
; RUN: not llc -start-before=prolog-epilog %t-duplicate.mir -o /dev/null 2>&1 | FileCheck %s --check-prefix=REJECT
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -save-temp-labels -stop-after=prolog-epilog %s -o %t.mir
; RUN: sed '/ADDXri/s/\.Lzeroize_resume_0/.Lwrong_continuation/' %t.mir > %t-wrong.mir
; RUN: not llc -mtriple=aarch64-unknown-linux-gnu -verify-machineinstrs -start-after=prolog-epilog %t-wrong.mir -o /dev/null 2>&1 | FileCheck %s --check-prefix=WRONG
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -mattr=+execute-only -filetype=obj < %s -o %t-xo
; RUN: llvm-readelf -S %t-xo | FileCheck %s --check-prefix=XO
; The branch to a thunk needs no help from the linker.
; RELOC-NOT: R_AARCH64_JUMP26
; A thunk is in its function's section, so an execute-only function stays
; execute-only.
; XO-NOT: PROGBITS {{.*}} AX {{ *[0-9]}}
; XO: .text PROGBITS {{.*}} AXy {{ *[0-9]}}
; XO-NOT: PROGBITS {{.*}} AX {{ *[0-9]}}
; REJECT: AArch64 stack clearing does not support this frame, calling convention, or exit
; WRONG: unsupported final unwind protocol
;
; Escaping cleanups retain the original erased allocation. A local thunk
; behind the function carries only restored caller context and a constant
; continuation. It allocates no bytes inside the function's original
; allocation, and its first unwind row depends on the function's extent.

declare i32 @__gxx_personality_v0(...)
declare void @action(i32)
declare void @event(i32) nounwind

; CHECK-LABEL: fixed48:
; CHECK: .cfi_def_cfa_offset 48
; CHECK: adrp x1, .Lzeroize_resume_[[CONT48:[0-9]+]]
; CHECK-NEXT: add x1, x1, :lo12:.Lzeroize_resume_[[CONT48]]
; CHECK: msr NZCV, xzr
; CHECK-NEXT: b .Lzeroize_resume_thunk[[THUNK48:[0-9]+]]
; CHECK: .cfi_def_cfa wsp, 48
; CHECK: .cfi_escape 0x16, 0x1e, 0x03, 0x85, 0x00, 0x06, 0x16, 0x15, 0x03, 0x85, 0x08, 0x06
; CHECK-NEXT: hint #0
; CHECK-NEXT: .Lzeroize_resume_[[CONT48]]:
; CHECK-NEXT: brk #0
; CHECK: .cfi_endproc
; CHECK: .text
; CHECK: .Lzeroize_resume_thunk[[THUNK48]]:
; CHECK-NEXT: .cfi_startproc
; CHECK-NEXT: .cfi_def_cfa_offset 48
; CHECK-NEXT: sub sp, sp, #32
; CHECK-NEXT: .cfi_def_cfa_offset 80
; CHECK-NEXT: stp x30, x21, [sp]
; CHECK-NEXT: .cfi_offset w30, -80
; CHECK-NEXT: .cfi_offset w21, -72
; CHECK-NEXT: stp xzr, x1, [sp, #16]
; CHECK-NEXT: mov x21, sp
; CHECK-NEXT: .cfi_def_cfa_offset 32
; CHECK-NEXT: .cfi_offset w30, -8
; CHECK-NEXT: .cfi_same_value w21
; CHECK-NEXT: mov x1, xzr
; CHECK-NEXT: bl _Unwind_Resume
; CHECK-NEXT: brk #0
; CHECK-NEXT: .cfi_endproc

define void @fixed48(i32 %value) #0 personality ptr @__gxx_personality_v0 {
entry:
  call void asm sideeffect "", "~{x19},~{x20},~{v8}"()
  invoke void @action(i32 %value) to label %normal unwind label %cleanup
normal:
  call void @event(i32 1)
  ret void
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @event(i32 1)
  resume {ptr, i32} %exception
}

; CHECK-LABEL: fixed64:
; CHECK: .cfi_def_cfa_offset 64
; CHECK: ldr x21,
; CHECK: adrp x1, .Lzeroize_resume_[[CONT64:[0-9]+]]
; CHECK-NEXT: add x1, x1, :lo12:.Lzeroize_resume_[[CONT64]]
; CHECK: msr NZCV, xzr
; CHECK-NEXT: b .Lzeroize_resume_thunk[[THUNK64:[0-9]+]]
; CHECK: .Lzeroize_resume_[[CONT64]]:
; CHECK: .Lzeroize_resume_thunk[[THUNK64]]:
; CHECK-NEXT: .cfi_startproc
; CHECK-NEXT: .cfi_def_cfa_offset 64
; CHECK-NEXT: sub sp, sp, #32
; CHECK-NEXT: .cfi_def_cfa_offset 96
; CHECK-NEXT: stp x30, x21, [sp]
; CHECK-NEXT: .cfi_offset w30, -96
; CHECK-NEXT: .cfi_offset w21, -88

define void @fixed64(i32 %value) #0 personality ptr @__gxx_personality_v0 {
entry:
  call void asm sideeffect "mov x21, #103", "~{x19},~{x20},~{x21},~{x22},~{v8}"()
  invoke void @action(i32 %value) to label %normal unwind label %cleanup
normal:
  call void @event(i32 1)
  ret void
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @event(i32 1)
  resume {ptr, i32} %exception
}

; CHECK-LABEL: two_cleanups:
; CHECK: adrp x1, .Lzeroize_resume_[[SHARED:[0-9]+]]
; CHECK: b .Lzeroize_resume_thunk[[THUNK2:[0-9]+]]
; CHECK: .Lzeroize_resume_[[SHARED]]:
; CHECK-NOT: .Lzeroize_resume_[[SHARED]]:
; CHECK: .Lzeroize_resume_thunk[[THUNK2]]:
; CHECK-NOT: .Lzeroize_resume_thunk{{[0-9]+}}:

define void @two_cleanups(i1 %side) #0 personality ptr @__gxx_personality_v0 {
entry:
  call void asm sideeffect "", "~{x19},~{x20},~{v8}"()
  br i1 %side, label %left, label %right
left:
  invoke void @action(i32 1) to label %normal unwind label %cleanup1
right:
  invoke void @action(i32 2) to label %normal unwind label %cleanup2
normal:
  ret void
cleanup1:
  %exception1 = landingpad {ptr, i32} cleanup
  call void @event(i32 1)
  resume {ptr, i32} %exception1
cleanup2:
  %exception2 = landingpad {ptr, i32} cleanup
  call void @event(i32 2)
  resume {ptr, i32} %exception2
}

; CFI: DW_CFA_def_cfa_offset: +48
; CFI: DW_CFA_def_cfa_offset: +80
; CFI: DW_CFA_offset: W30 -80
; CFI: DW_CFA_offset: W21 -72
; CFI: DW_CFA_def_cfa_offset: +32
; CFI: DW_CFA_offset: W30 -8
; CFI: DW_CFA_same_value: W21
; CFI: DW_CFA_val_expression: W30 DW_OP_breg21 W21+0, DW_OP_deref
; CFI: DW_CFA_val_expression: W21 DW_OP_breg21 W21+8, DW_OP_deref

attributes #0 = { uwtable "frame-pointer"="all" "zeroize-stack"="used" "zeroize-flags" "zero-call-used-regs"="all" }
