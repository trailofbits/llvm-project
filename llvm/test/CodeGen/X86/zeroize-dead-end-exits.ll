; RUN: llc -O0 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs %s -o - | FileCheck %s --check-prefixes=CHECK,PLAIN
; RUN: llc -O2 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs %s -o - | FileCheck %s --check-prefixes=CHECK,PLAIN
; RUN: llc -O0 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf,+retpoline -verify-machineinstrs %s -o - | FileCheck %s --check-prefixes=CHECK,THUNK
; RUN: llc -O2 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf,+retpoline -verify-machineinstrs %s -o - | FileCheck %s --check-prefixes=CHECK,THUNK
;
; A block that ends in a trap, or in a call that neither returns nor unwinds,
; is not an exit to protect. A function with a personality must accept it as
; one without does. The return and the resume are still cleared, and nothing
; is cleared on the dead end.
; CHECK-LABEL: trap:
; CHECK: movq $0, (%rsp)
; CHECK: sahf
; CHECK: retq
; CHECK: # %dead
; CHECK-NOT: movq $0
; CHECK-NOT: sahf
; CHECK: ud2
; CHECK: movq $0, (%rsp)
; CHECK: sahf
; CHECK-NEXT: callq _Unwind_Resume

; CHECK-LABEL: ubsan_trap:
; CHECK: retq
; CHECK: # %dead
; CHECK-NOT: sahf
; CHECK: ud1l
; CHECK: sahf
; CHECK-NEXT: callq _Unwind_Resume

; CHECK-LABEL: noreturn_call:
; CHECK: retq
; CHECK: # %dead
; CHECK-NOT: sahf
; CHECK: callq abort
; CHECK: sahf
; CHECK-NEXT: callq _Unwind_Resume

; CHECK-LABEL: noreturn_indirect:
; CHECK: retq
; CHECK: # %dead
; CHECK-NOT: sahf
; PLAIN: callq *
; THUNK: callq __llvm_retpoline_r11
; CHECK: sahf
; CHECK-NEXT: callq _Unwind_Resume

; With -fno-plt the callee is named in a GOT-relative memory operand, and a
; retpoline replaces it with a thunk. Neither form changes the answer.
; CHECK-LABEL: noreturn_got:
; CHECK: retq
; CHECK: # %dead
; CHECK-NOT: sahf
; PLAIN: callq *exit_now@GOTPCREL(%rip)
; THUNK: callq __llvm_retpoline_r11
; CHECK: sahf
; CHECK-NEXT: callq _Unwind_Resume

; The attributes of an alias the linker cannot replace are those of its
; target.
; CHECK-LABEL: noreturn_alias:
; CHECK: retq
; CHECK: # %dead
; CHECK-NOT: sahf
; CHECK: callq fatal_alias
; CHECK: sahf
; CHECK-NEXT: callq _Unwind_Resume

; A catch-all handler may end the same way.
; CHECK-LABEL: caught_noreturn:
; CHECK: sahf
; CHECK: retq
; CHECK: callq abort

declare i32 @__gxx_personality_v0(...)
declare i32 @may_throw()
declare void @clean()
declare void @abort() noreturn nounwind
declare void @exit_now() noreturn nounwind nonlazybind
declare void @llvm.trap()

@fatal_alias = alias void (), ptr @fatal
define void @fatal() noreturn nounwind {
  call void @llvm.trap()
  unreachable
}
declare void @llvm.ubsantrap(i8)

define i32 @trap(i1 %bad) #0 personality ptr @__gxx_personality_v0 {
  br i1 %bad, label %dead, label %live
live:
  %result = invoke i32 @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 %result
dead:
  call void @llvm.trap()
  unreachable
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

define i32 @ubsan_trap(i1 %bad) #0 personality ptr @__gxx_personality_v0 {
  br i1 %bad, label %dead, label %live
live:
  %result = invoke i32 @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 %result
dead:
  call void @llvm.ubsantrap(i8 3)
  unreachable
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

define i32 @noreturn_call(i1 %bad) #0 personality ptr @__gxx_personality_v0 {
  br i1 %bad, label %dead, label %live
live:
  %result = invoke i32 @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 %result
dead:
  call void @abort()
  unreachable
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

define i32 @noreturn_indirect(i1 %bad, ptr %target) #0 personality ptr @__gxx_personality_v0 {
  br i1 %bad, label %dead, label %live
live:
  %result = invoke i32 @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 %result
dead:
  call void %target() noreturn nounwind
  unreachable
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

define i32 @noreturn_got(i1 %bad) #0 personality ptr @__gxx_personality_v0 {
  br i1 %bad, label %dead, label %live
live:
  %result = invoke i32 @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 %result
dead:
  call void @exit_now()
  unreachable
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

define i32 @noreturn_alias(i1 %bad) #0 personality ptr @__gxx_personality_v0 {
  br i1 %bad, label %dead, label %live
live:
  %result = invoke i32 @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 %result
dead:
  call void @fatal_alias()
  unreachable
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

define i32 @caught_noreturn(i32 %value) #0 personality ptr @__gxx_personality_v0 {
  %result = invoke i32 @may_throw() to label %normal unwind label %catch
normal:
  ret i32 %result
catch:
  %exception = landingpad {ptr, i32} catch ptr null
  call void @abort()
  unreachable
}

attributes #0 = { uwtable "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" }
