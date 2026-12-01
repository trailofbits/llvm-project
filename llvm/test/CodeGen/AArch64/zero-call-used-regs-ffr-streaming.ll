; RUN: split-file %s %t
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sve,+sme -verify-machineinstrs \
; RUN:   %t/body.ll -o - | FileCheck %s --check-prefix=BODY
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sve,+sme -verify-machineinstrs \
; RUN:   %t/resume.ll -o - 2>&1 | FileCheck %s --check-prefix=RESUME
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sve,+sme,+sme-fa64 -verify-machineinstrs \
; RUN:   %t/resume.ll -o - | FileCheck %s --check-prefix=RESUME-FA64
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sve -verify-machineinstrs \
; RUN:   %t/alias.ll -o - | FileCheck %s --check-prefix=ALIAS
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sve,+sme -verify-machineinstrs \
; RUN:   %t/alias.ll -o - | FileCheck %s --check-prefix=ALIAS
; RUN: not llc -mtriple=aarch64-linux-gnu -mattr=+sve,+sme -verify-machineinstrs \
; RUN:   %t/streaming.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=STREAMING
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sve,+sme,+sme-fa64 -verify-machineinstrs \
; RUN:   %t/streaming.ll -o - | FileCheck %s --check-prefix=STREAMING-FA64
; RUN: not llc -mtriple=aarch64-linux-gnu -mattr=+sve -verify-machineinstrs \
; RUN:   %t/resume.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=RESUME-NOSME
; RUN: llc -mtriple=aarch64-linux-gnu -mattr=+sve -verify-machineinstrs \
; RUN:   %t/compatible-caller.ll -o - | FileCheck %s --check-prefix=COMPAT-CALLER
; RUN: not llc -mtriple=aarch64-linux-gnu -mattr=+sve -verify-machineinstrs \
; RUN:   %t/compatible.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=COMPAT
; RUN: not llc -mtriple=aarch64-linux-gnu -mattr=+sve,+sme -verify-machineinstrs \
; RUN:   %t/compatible.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=COMPAT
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

; A non-streaming function enters streaming mode in front of a call to a
; streaming unwind routine. Entering the mode there zeroes FFR, so that exit
; has no FFR clear. Its ordinary return is unaffected.
;--- resume.ll
declare i32 @__gxx_personality_v0(...)
declare void @may_throw()
declare void @cleanup()
declare void @_Unwind_Resume(ptr) "aarch64_pstate_sm_enabled"

define void @streaming_resume() "zero-call-used-regs"="all" personality ptr @__gxx_personality_v0 {
; Without SME the transition in front of a streaming callee is not relied on.
; RESUME-NOSME: error: {{.*}}in function streaming_resume {{.*}}"zero-call-used-regs" cannot clear FFR at an exit of unknown streaming mode without SME FA64
; RESUME-NOSME-NOT: error:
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
; with SME even when it is compiled without SME. Its return cannot be cleared
; on the streaming path, with or without SME.
;--- compatible.ll
define void @compatible() "zero-call-used-regs"="all" "aarch64_pstate_sm_compatible" {
; COMPAT: error: {{.*}}in function compatible {{.*}}"zero-call-used-regs" cannot clear FFR at an exit of unknown streaming mode without SME FA64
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

; A streaming-compatible function leaves streaming mode in front of a call to
; a non-streaming unwind routine, with or without SME, so FFR can be cleared
; there. The function has no return, whose mode would be unknown.
;--- compatible-caller.ll
declare i32 @__gxx_personality_v0(...)
declare void @may_throw()
declare void @cleanup()
declare void @_Unwind_Resume(ptr)

define void @compatible_caller() "zero-call-used-regs"="all" "aarch64_pstate_sm_compatible" personality ptr @__gxx_personality_v0 {
; COMPAT-CALLER-LABEL: compatible_caller:
; COMPAT-CALLER: bl cleanup
; COMPAT-CALLER: smstop sm
; COMPAT-CALLER: wrffr p0.b
; COMPAT-CALLER: bl _Unwind_Resume
entry:
  invoke void @may_throw() to label %ok unwind label %lpad
ok:
  br label %ok
lpad:
  %e = landingpad { ptr, i32 } cleanup
  call void @cleanup()
  resume { ptr, i32 } %e
}

; FFR is caller-saved: a streaming caller or callee built with FA64 can leave
; it set, and no mode change resets it in front of a streaming return. Without
; FA64 that return cannot be cleared, whether or not the function makes calls.
;--- streaming.ll
declare void @streaming_helper() "aarch64_pstate_sm_enabled"

define i64 @streaming_leaf(i64 %value) "zero-call-used-regs"="all" "aarch64_pstate_sm_enabled" {
; STREAMING: error: {{.*}}in function streaming_leaf {{.*}}"zero-call-used-regs" cannot clear FFR in streaming mode without SME FA64
; STREAMING-FA64-LABEL: streaming_leaf:
; STREAMING-FA64: wrffr p0.b
; STREAMING-FA64: ret
  ret i64 %value
}

define i64 @streaming_calls(i64 %value) "zero-call-used-regs"="all" "aarch64_pstate_sm_enabled" {
; STREAMING: error: {{.*}}in function streaming_calls {{.*}}"zero-call-used-regs" cannot clear FFR in streaming mode without SME FA64
; STREAMING-FA64-LABEL: streaming_calls:
; STREAMING-FA64: bl streaming_helper
; STREAMING-FA64: wrffr p0.b
; STREAMING-FA64: ret
  call void @streaming_helper()
  ret i64 %value
}

; Call lowering does not look through an alias: it calls one as a
; non-streaming function, so a non-streaming caller is still non-streaming in
; front of the call, and the exit's mode is known.
;--- alias.ll
declare i32 @__gxx_personality_v0(...)
declare void @may_throw()
declare void @cleanup()
declare void @llvm.aarch64.sve.setffr()

define void @resume_impl(ptr %exception) {
  unreachable
}
@_Unwind_Resume = alias void (ptr), ptr @resume_impl

define void @alias_resume() "zero-call-used-regs"="used" personality ptr @__gxx_personality_v0 {
; ALIAS-NOT: error:
; ALIAS-LABEL: alias_resume:
; ALIAS: bl cleanup
; ALIAS: wrffr p0.b
; ALIAS-NEXT: bl _Unwind_Resume
entry:
  call void @llvm.aarch64.sve.setffr()
  invoke void @may_throw() to label %ok unwind label %lpad
ok:
  ret void
lpad:
  %e = landingpad { ptr, i32 } cleanup
  call void @cleanup()
  resume { ptr, i32 } %e
}
