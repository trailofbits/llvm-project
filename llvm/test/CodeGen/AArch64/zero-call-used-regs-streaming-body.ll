; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sme2 -verify-machineinstrs %s -o - \
; RUN:   | FileCheck %s --check-prefixes=CHECK,SME
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sme2,+sve,+sme-fa64 -verify-machineinstrs %s -o - \
; RUN:   | FileCheck %s --check-prefixes=CHECK,SVE

; The SVE variant needs FA64 to clear FFR at the streaming-compatible exits,
; whose mode is not known. The locally streaming return does not need it;
; zero-call-used-regs-ffr-streaming.ll covers that return without FA64.
; The SME-only variant still exercises the path without FA64.

; A locally streaming function returns in non-streaming mode. SVE instructions
; are only legal at that exit when the target has SVE itself. Without SVE,
; SMSTOP has already zeroed the predicate registers and the upper Z-register
; bits, so only the low 128 bits of the vector registers remain to clear.

declare void @streaming_callee() "aarch64_pstate_sm_enabled"

define i64 @used_counter(i64 %start, i64 %end) "zero-call-used-regs"="used" "aarch64_pstate_sm_body" {
; CHECK-LABEL: used_counter:
; CHECK: cntp x0, pn8.b, vlx2
; CHECK: smstop sm
; SME-NOT: pfalse
; SVE: pfalse p8.b
; CHECK: ret
  %counter = call target("aarch64.svcount") @llvm.aarch64.sve.whilelo.c8(
      i64 %start, i64 %end, i32 2)
  %count = call i64 @llvm.aarch64.sve.cntp.c8(target("aarch64.svcount") %counter, i32 2)
  ret i64 %count
}

define i64 @all_regs(i64 %value) "zero-call-used-regs"="all" "aarch64_pstate_sm_body" {
; CHECK-LABEL: all_regs:
; CHECK: smstop sm
; SME-NOT: {{z[0-9]+\.d|pfalse}}
; SME: fmov d0, xzr
; SME-NOT: {{z[0-9]+\.d|pfalse}}
; SME: fmov d31, xzr
; SME-NOT: {{z[0-9]+\.d|pfalse}}
; SVE: mov z0.d, #0
; SVE: mov z31.d, #0
; SVE: pfalse p0.b
; SVE-DAG: pfalse p15.b
; SVE-DAG: wrffr p0.b
; CHECK: ret
  call void @streaming_callee()
  ret i64 %value
}

; A streaming-compatible interface returns in the caller's mode. A streaming
; caller skips SMSTOP, so the predicate still holds the body's value, and PFALSE
; is only executable on that path when the target has no SVE. The exit tests
; PSTATE.SM, and the register that held it is cleared afterwards.
define i64 @compatible_counter(i64 %start, i64 %end) "zero-call-used-regs"="used" "aarch64_pstate_sm_compatible" "aarch64_pstate_sm_body" {
; CHECK-LABEL: compatible_counter:
; CHECK: cntp x0, pn8.b, vlx2
; CHECK: tbnz w{{[0-9]+}}, #0, [[SKIP:.LBB[0-9_]+]]
; CHECK: smstop sm
; CHECK-NEXT: [[SKIP]]:
; SME: mrs x[[MODE:[0-9]+]], SVCR
; SME-NEXT: tbz w[[MODE]], #0, [[TAIL:.LBB[0-9_]+]]
; SME-NEXT: // %bb.
; SME-NEXT: pfalse p8.b
; SME: [[TAIL]]:
; SME: mov x[[MODE]], #0
; SVE-NOT: SVCR
; SVE: pfalse p8.b
; CHECK: ret
  %counter = call target("aarch64.svcount") @llvm.aarch64.sve.whilelo.c8(
      i64 %start, i64 %end, i32 2)
  %count = call i64 @llvm.aarch64.sve.cntp.c8(target("aarch64.svcount") %counter, i32 2)
  ret i64 %count
}

; A streaming-compatible interface also needs the mode test when the body
; never changes PSTATE.SM. In "all" mode the predicates are selected even in
; an empty function.
define void @compatible_all() "zero-call-used-regs"="all" "aarch64_pstate_sm_compatible" {
; CHECK-LABEL: compatible_all:
; SME: mrs x[[SCRATCH:[0-9]+]], SVCR
; SME-NEXT: tbz w[[SCRATCH]], #0, [[DONE:.LBB[0-9_]+]]
; SME: pfalse p0.b
; SME: pfalse p15.b
; SME: [[DONE]]:
; SME: mov x[[SCRATCH]], #0
; SVE-NOT: SVCR
; SVE: pfalse p0.b
; SVE-DAG: pfalse p15.b
; SVE-DAG: wrffr p0.b
; CHECK: ret
  ret void
}

; Inline assembly that branches away leaves a locally streaming function from
; its body, in streaming mode and with no SMSTOP in front of it. The predicate
; still holds the body's value there and PFALSE is executable.
define void @asm_exit(i64 %start, i64 %end) "zero-call-used-regs"="used" "aarch64_pstate_sm_body" {
; CHECK-LABEL: asm_exit:
; CHECK: smstart sm
; CHECK: cntp x0, pn8.b, vlx2
; CHECK-NOT: {{smstop|SVCR}}
; CHECK: pfalse p8.b
; CHECK-NOT: {{smstop|SVCR}}
; CHECK: b sink
  %counter = call target("aarch64.svcount") @llvm.aarch64.sve.whilelo.c8(
      i64 %start, i64 %end, i32 2)
  %count = call i64 @llvm.aarch64.sve.cntp.c8(target("aarch64.svcount") %counter, i32 2)
  call void asm sideeffect "b sink", "{x0}"(i64 %count)
  unreachable
}

; The same exit of a streaming-compatible function is reached in the caller's
; mode, so the predicate clears need the mode test.
define void @compatible_asm_exit(i64 %value) "zero-call-used-regs"="all" "aarch64_pstate_sm_compatible" {
; CHECK-LABEL: compatible_asm_exit:
; SME: mrs x[[SCRATCH:[0-9]+]], SVCR
; SME-NEXT: tbz w[[SCRATCH]], #0, [[DONE:.LBB[0-9_]+]]
; SME: pfalse p0.b
; SME: pfalse p15.b
; SME: [[DONE]]:
; SME: mov x[[SCRATCH]], #0
; SVE-NOT: SVCR
; SVE: pfalse p0.b
; SVE-DAG: pfalse p15.b
; SVE-DAG: wrffr p0.b
; CHECK: b sink
  call void asm sideeffect "b sink", "{x0}"(i64 %value)
  unreachable
}
