; RUN: not llc -O0 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs %s -o /dev/null 2>&1 | FileCheck %s
; RUN: not llc -O2 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs %s -o /dev/null 2>&1 | FileCheck %s
;
; A terminal call that can unwind passes the frame, and inline assembly before
; a trap may leave the function. Neither is a dead end.
; CHECK: in function unknown_named {{.*}}X86 stack clearing does not support
; CHECK: in function unknown_indirect {{.*}}X86 stack clearing does not support
; CHECK: in function asm_before_trap {{.*}}X86 stack clearing does not support
; CHECK: in function unwind_before_trap {{.*}}X86 stack clearing does not support
; CHECK: in function returning_unwind_before_trap {{.*}}X86 stack clearing does not support
; CHECK: in function replaceable_alias {{.*}}X86 stack clearing does not support
; CHECK: in function local_stack_chk_fail {{.*}}X86 stack clearing does not support
; CHECK: in function unknown_personality {{.*}}X86 stack clearing does not support

declare i32 @__gxx_personality_v0(...)
declare i32 @custom_personality(...)
declare void @may_throw()
declare void @unknown_terminal() noreturn
declare void @llvm.trap()

define i32 @unknown_named(i32 %result) #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %normal unwind label %catch
normal:
  ret i32 %result
catch:
  %exception = landingpad {ptr, i32} catch ptr null
  call void @unknown_terminal()
  unreachable
}

define i32 @unknown_indirect(ptr %target, i32 %result) #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %normal unwind label %catch
normal:
  ret i32 %result
catch:
  %exception = landingpad {ptr, i32} catch ptr null
  notail call void %target() noreturn
  unreachable
}

define i32 @asm_before_trap(i32 %result) #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %normal unwind label %catch
normal:
  ret i32 %result
catch:
  %exception = landingpad {ptr, i32} catch ptr null
  call void asm sideeffect "jmp external_exit", ""()
  call void @llvm.trap()
  unreachable
}

; A trap after the call does not stop the exception the call can raise.
define i32 @unwind_before_trap(i32 %result) #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %normal unwind label %catch
normal:
  ret i32 %result
catch:
  %exception = landingpad {ptr, i32} catch ptr null
  call void @unknown_terminal()
  call void @llvm.trap()
  unreachable
}

; The call need not be marked noreturn for its exception to escape.
declare void @may_return_or_throw()
define i32 @returning_unwind_before_trap(i32 %result) #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %normal unwind label %catch
normal:
  ret i32 %result
catch:
  %exception = landingpad {ptr, i32} catch ptr null
  call void @may_return_or_throw()
  call void @llvm.trap()
  unreachable
}

; The linker may bind a weak alias to another definition, so the attributes
; of its current target say nothing about the call.
@weak_fatal = weak alias void (), ptr @fatal
define void @fatal() noreturn nounwind {
  call void @llvm.trap()
  unreachable
}

define i32 @replaceable_alias(i32 %result) #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %normal unwind label %catch
normal:
  ret i32 %result
catch:
  %exception = landingpad {ptr, i32} catch ptr null
  call void @weak_fatal()
  unreachable
}

; A local function is not the stack protector's failure routine, and this
; caller has no stack protector.
define private void @__stack_chk_fail() noreturn {
  call void @unknown_terminal()
  unreachable
}

define i32 @local_stack_chk_fail(i32 %result) #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %normal unwind label %catch
normal:
  ret i32 %result
catch:
  %exception = landingpad {ptr, i32} catch ptr null
  call void @__stack_chk_fail()
  unreachable
}

define i32 @unknown_personality(i32 %result) #0 personality ptr @custom_personality {
entry:
  invoke void @may_throw() to label %normal unwind label %catch
normal:
  ret i32 %result
catch:
  %exception = landingpad {ptr, i32} catch ptr null
  ret i32 37
}

attributes #0 = { uwtable "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" }
