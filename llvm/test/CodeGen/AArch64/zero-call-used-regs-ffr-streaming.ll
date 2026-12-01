; RUN: split-file %s %t
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sve,+sme -verify-machineinstrs \
; RUN:   %t/body.ll -o - | FileCheck %s --check-prefix=BODY
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sve,+sme -verify-machineinstrs \
; RUN:   %t/resume.ll -o - 2>&1 | FileCheck %s --check-prefix=RESUME
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sve,+sme,+sme-fa64 -verify-machineinstrs \
; RUN:   %t/resume.ll -o - | FileCheck %s --check-prefix=RESUME-FA64
; RUN: not llc -mtriple=aarch64-linux-gnu -mattr=+sve -verify-machineinstrs \
; RUN:   %t/compatible.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=COMPAT
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sve,+sme -verify-machineinstrs \
; RUN:   %t/compatible.ll -o - | FileCheck %s --check-prefix=COMPAT-SME
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sve,+sme -verify-machineinstrs \
; RUN:   %t/compatible-resume.ll -o - | FileCheck %s --check-prefix=COMPAT-RESUME

; WRFFR is not executable in streaming mode without FA64. Whether it can clear
; FFR depends on the mode at the exit, not on the mode of the function body.

; A locally streaming function has left streaming mode in front of its return.
;--- body.ll
declare void @streaming_callee() "aarch64_pstate_sm_enabled"

define i64 @locally_streaming(i64 %value) "zero-call-used-regs"="all" "aarch64_pstate_sm_body" {
; BODY-LABEL: locally_streaming:
; BODY: smstop sm
; BODY: wrffr p0.b
; BODY: ret
  call void @streaming_callee()
  ret i64 %value
}

; A streaming function returns in streaming mode. FFR cannot be written there
; without FA64, so the return clears the predicates and has no FFR clear.
define i64 @streaming(i64 %value) "zero-call-used-regs"="all" "aarch64_pstate_sm_enabled" {
; BODY-LABEL: streaming:
; BODY: pfalse p15.b
; BODY-NOT: wrffr
; BODY: ret
  ret i64 %value
}

; A non-streaming function enters streaming mode in front of a call to a
; streaming unwind routine. Entering the mode zeroes FFR, and without FA64
; nothing can write it there, so that exit has no FFR clear. Its ordinary
; return is unaffected.
;--- resume.ll
declare i32 @__gxx_personality_v0(...)
declare void @may_throw()
declare void @cleanup()
declare void @_Unwind_Resume(ptr) "aarch64_pstate_sm_enabled"

define void @streaming_resume() "zero-call-used-regs"="all" personality ptr @__gxx_personality_v0 {
; RESUME-NOT: error:
; RESUME-LABEL: streaming_resume:
; RESUME: wrffr p0.b
; RESUME: ret
; RESUME: smstart sm
; RESUME-NOT: wrffr
; RESUME: bl _Unwind_Resume
; RESUME-FA64-LABEL: streaming_resume:
; RESUME-FA64: wrffr p0.b
; RESUME-FA64: ret
; RESUME-FA64: smstart sm
; RESUME-FA64: wrffr p0.b
; RESUME-FA64: bl _Unwind_Resume
entry:
  invoke void @may_throw() to label %ok unwind label %lpad
ok:
  ret void
lpad:
  %e = landingpad { ptr, i32 } cleanup
  call void @cleanup()
  resume { ptr, i32 } %e
}

; A streaming-compatible function can be called in streaming mode on hardware
; with SME even when it is compiled without SME.
;--- compatible.ll
define void @compatible() "zero-call-used-regs"="all" "aarch64_pstate_sm_compatible" {
; COMPAT: error: {{.*}}in function compatible {{.*}}"zero-call-used-regs" cannot clear FFR at an exit of unknown streaming mode without SME FA64
; With SME the exit reads the mode and clears FFR on the non-streaming path.
; COMPAT-SME-LABEL: compatible:
; COMPAT-SME: mrs [[MODE:x[0-9]+]], SVCR
; COMPAT-SME-NEXT: tbnz {{w[0-9]+}}, #0, [[TAIL:\.LBB[0-9_]+]]
; COMPAT-SME: pfalse [[P:p[0-9]+]].b
; COMPAT-SME-NEXT: wrffr [[P]].b
; COMPAT-SME: [[TAIL]]:
; COMPAT-SME: mov [[MODE]], #0
; COMPAT-SME-NOT: wrffr
; COMPAT-SME: ret
  ret void
}

; A streaming-compatible unwind routine is called without a mode change, so a
; non-streaming function is still non-streaming in front of the call.
;--- compatible-resume.ll
declare i32 @__gxx_personality_v0(...)
declare void @may_throw()
declare void @cleanup()
declare void @_Unwind_Resume(ptr) "aarch64_pstate_sm_compatible"

define void @compatible_resume() "zero-call-used-regs"="all" personality ptr @__gxx_personality_v0 {
; COMPAT-RESUME-LABEL: compatible_resume:
; COMPAT-RESUME: bl cleanup
; COMPAT-RESUME-NOT: smstart
; COMPAT-RESUME: wrffr p0.b
; COMPAT-RESUME-NOT: smstart
; COMPAT-RESUME: bl _Unwind_Resume
entry:
  invoke void @may_throw() to label %ok unwind label %lpad
ok:
  ret void
lpad:
  %e = landingpad { ptr, i32 } cleanup
  call void @cleanup()
  resume { ptr, i32 } %e
}
