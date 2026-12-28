; RUN: split-file %s %t
; RUN: cat %t/body.ll %t/slh.ll > %t/hardened.ll
; RUN: cat %t/body.ll %t/plain.ll > %t/control.ll
; RUN: llc -mtriple=aarch64-linux-gnu -O0 -verify-machineinstrs %t/control.ll -o - | FileCheck %t/body.ll
; RUN: llc -mtriple=aarch64-linux-gnu -O2 %t/control.ll -o - | FileCheck %t/body.ll
; RUN: llc -mtriple=aarch64-linux-gnu -O0 -verify-machineinstrs %t/hardened.ll -o - | FileCheck %t/body.ll
; RUN: llc -mtriple=aarch64-linux-gnu -O2 %t/hardened.ll -o - | FileCheck %t/body.ll
; RUN: llc -mtriple=aarch64-linux-gnu -O2 -global-isel -global-isel-abort=1 %t/hardened.ll -o - \
; RUN:   | FileCheck %t/body.ll
; RUN: llc -mtriple=aarch64-linux-gnu -O0 -verify-machineinstrs %t/exits.ll -o - | FileCheck %t/exits.ll
; RUN: llc -mtriple=aarch64-linux-gnu -O2 -verify-machineinstrs %t/exits.ll -o - \
; RUN:   | FileCheck %t/exits.ll --check-prefixes=CHECK,O2
; RUN: llc -mtriple=aarch64-linux-gnu -O0 -verify-machineinstrs %t/verify.ll \
; RUN:   -stop-after=aarch64-speculation-hardening -o - | sed '/CFI_INSTRUCTION/d' > %t/good.mir
; RUN: sed '/x16 = MOVZXi 0, 0/d' %t/good.mir > %t/bad.mir
; RUN: llc -mtriple=aarch64-linux-gnu -O0 -verify-machineinstrs %t/good.mir \
; RUN:   -start-after=aarch64-speculation-hardening -o /dev/null
; RUN: not llc -mtriple=aarch64-linux-gnu -O0 -verify-machineinstrs %t/bad.mir \
; RUN:   -start-after=aarch64-speculation-hardening -o /dev/null 2>&1 | FileCheck %s --check-prefix=VERIFY

; VERIFY: X16 is not proven zero at return

; Speculative load hardening reserves X16, but inline assembly and callees can
; still leave protected data there. It must be cleared at every exit.

;--- body.ll
; CHECK-LABEL: clobber_x16:
; CHECK: mov x16, x{{[0-9]+}}
; CHECK: mov x16, {{#0|xzr}}
; CHECK: ret
define i64 @clobber_x16(i64 %secret) #0 {
  call void asm sideeffect "mov x16, $0", "r,~{x16}"(i64 %secret) nounwind
  ret i64 0
}

; CHECK-LABEL: clobber_w16:
; CHECK: mov w16, w{{[0-9]+}}
; CHECK: mov x16, {{#0|xzr}}
; CHECK: ret
define i64 @clobber_w16(i32 %secret) #0 {
  call void asm sideeffect "mov w16, ${0:w}", "r,~{w16}"(i32 %secret) nounwind
  ret i64 0
}

; CHECK-LABEL: output_x16:
; CHECK: mov x16, x{{[0-9]+}}
; CHECK: mov x16, {{#0|xzr}}
; CHECK: ret
define i64 @output_x16(i64 %secret) #0 {
  %out = call i64 asm sideeffect "mov $0, $1", "={x16},r"(i64 %secret) nounwind
  %low = and i64 %out, 1
  ret i64 %low
}

; The compiler itself copies the operand into X16.
; CHECK-LABEL: input_x16:
; CHECK: mov x16, x{{[0-9]+}}
; CHECK: mov x16, {{#0|xzr}}
; CHECK: ret
define i64 @input_x16(i64 %secret) #0 {
  call void asm sideeffect "// use $0", "{x16}"(i64 %secret) nounwind
  ret i64 0
}

; CHECK-LABEL: one_path:
; CHECK: mov x16, x{{[0-9]+}}
; CHECK: mov x16, {{#0|xzr}}
; CHECK: ret
define i64 @one_path(i64 %secret, i1 %cond) #0 {
  br i1 %cond, label %asm, label %exit

asm:
  call void asm sideeffect "mov x16, $0", "r,~{x16}"(i64 %secret) nounwind
  br label %exit

exit:
  ret i64 0
}

;--- slh.ll
attributes #0 = { speculative_load_hardening "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }

;--- plain.ll
attributes #0 = { "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }

;--- exits.ll
declare i64 @callee(i64)
declare void @may_throw()
declare void @llvm.sideeffect()
declare i32 @__gxx_personality_v0(...)

; The callee's X16 must not survive.
; CHECK-LABEL: after_call:
; CHECK: bl callee
; CHECK: mov x16, #0
; CHECK: ret
define i64 @after_call(i64 %secret) #0 {
  %result = call i64 @callee(i64 %secret)
  %low = and i64 %result, 1
  ret i64 %low
}

; The mask still hardens the load.
; CHECK-LABEL: masked_load:
; CHECK: csetm x16, ne
; CHECK: csel x16, x16, xzr
; O2: and x{{[0-9]+}}, x{{[0-9]+}}, x16
; CHECK: mov x16, #0
; CHECK: ret
define i64 @masked_load(ptr %p, i64 %i) #0 {
  %cond = icmp ult i64 %i, 8
  br i1 %cond, label %load, label %exit

load:
  %addr = getelementptr i64, ptr %p, i64 %i
  %value = load i64, ptr %addr
  ret i64 %value

exit:
  ret i64 0
}

; CHECK-LABEL: resume:
; CHECK: mov x16, #0
; CHECK: ret
; CHECK: mov x16, #0
; CHECK: b .Lzeroize_resume_thunk
define void @resume() #0 personality ptr @__gxx_personality_v0 {
  invoke void @may_throw() to label %done unwind label %cleanup

done:
  ret void

cleanup:
  %exn = landingpad { ptr, i32 } cleanup
  call void @llvm.sideeffect()
  resume { ptr, i32 } %exn
}

; CHECK-LABEL: tail_call:
; CHECK: mov x16, #0
; CHECK: b callee
define i64 @tail_call(i64 %x) #1 {
  %result = tail call i64 @callee(i64 %x)
  ret i64 %result
}

; X16 is not an argument register, so this mode leaves it alone.
; CHECK-LABEL: arg_only:
; CHECK-NOT: mov x16, #0
; CHECK: ret
define i64 @arg_only(i64 %x) speculative_load_hardening "zero-call-used-regs"="all-arg" {
  ret i64 %x
}

; CHECK-LABEL: no_clearing:
; CHECK-NOT: mov x16, #0
; CHECK: ret
define i64 @no_clearing(i64 %x) speculative_load_hardening {
  ret i64 %x
}

attributes #0 = { speculative_load_hardening uwtable "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }
attributes #1 = { speculative_load_hardening "zero-call-used-regs"="all" }

;--- verify.ll
define i64 @verify(i64 %x) speculative_load_hardening "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" {
  ret i64 %x
}
