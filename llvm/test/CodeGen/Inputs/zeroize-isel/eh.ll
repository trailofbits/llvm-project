declare i32 @__gxx_personality_v0(...)
declare void @callee()
declare void @clean() nounwind

define void @cleanup() "zeroize-stack"="used" "zero-call-used-regs"="all" "zeroize-flags" personality ptr @__gxx_personality_v0 {
  %slot = alloca i32, align 4
  store volatile i32 42, ptr %slot
  invoke void @callee() to label %ok unwind label %bad
ok:
  ret void
bad:
  %e = landingpad { ptr, i32 } cleanup
  call void @clean()
  resume { ptr, i32 } %e
}

; CHECK-LABEL: cleanup:
; X86: callq clean
; X86: movq $0, (%rsp)
; X86: sahf
; X86: callq _Unwind_Resume
; A64: bl clean
; A64: stp xzr, xzr, [x9]
; A64: msr NZCV, xzr
; A64: bl _Unwind_Resume
; ARM: bl clean
; ARM: mov{{s?}} r3, #0
; ARM: str r3, [r0]
; ARM: .Larm_zeroize_carrier_
; ARM: msr APSR_nzcvq,
; ARM: bx r12
