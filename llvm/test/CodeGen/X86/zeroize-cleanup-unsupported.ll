; RUN: not llc -O0 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs %s -o /dev/null 2>&1 | FileCheck %s
; RUN: not llc -O2 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs %s -o /dev/null 2>&1 | FileCheck %s
; CHECK: error: {{.*}}in function dynamic_frame {{.*}}X86 stack clearing does not support
; CHECK: error: {{.*}}in function realigned_frame {{.*}}X86 stack clearing does not support
; CHECK: error: {{.*}}in function has_handler {{.*}}X86 stack clearing does not support
; CHECK: error: {{.*}}in function cast_resume {{.*}}X86 stack clearing does not support
; CHECK: error: {{.*}}in function folded_resume {{.*}}X86 stack clearing does not support
; CHECK: error: {{.*}}in function no_guard {{.*}}X86 stack clearing does not support
; CHECK: error: {{.*}}in function unwind_before_failure {{.*}}X86 stack clearing does not support
; CHECK: error: {{.*}}in function exception_filter {{.*}}X86 stack clearing does not support
; CHECK: error: {{.*}}in function unknown_personality {{.*}}X86 stack clearing does not support
; CHECK: error: {{.*}}in function stack_only {{.*}}X86 stack clearing does not support
; CHECK: error: {{.*}}in function flags_only {{.*}}"zeroize-flags" is not supported

declare i32 @__gxx_personality_v0(...)
; A nounwind declaration must not turn the resume into a dead end, which would
; skip the checks stack_only and flags_only rely on.
declare void @_Unwind_Resume(ptr) nounwind
declare void @may_throw()
declare void @clean()
declare i32 @custom_personality(...)
declare void @use(ptr)
declare void @__stack_chk_fail() noreturn

define i32 @dynamic_frame(i32 %result, i64 %size) "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" "frame-pointer"="all" personality ptr @__gxx_personality_v0 {
  %slot = alloca i8, i64 %size, align 8
  call void @use(ptr %slot)
  invoke void @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 %result
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

define i32 @realigned_frame(i32 %result) "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" "frame-pointer"="all" personality ptr @__gxx_personality_v0 {
  %slot = alloca i64, align 64
  call void @use(ptr %slot)
  invoke void @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 %result
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

define i32 @has_handler(i32 %result) "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" personality ptr @__gxx_personality_v0 {
  %slot = alloca i32, align 4
  store volatile i32 42, ptr %slot
  invoke void @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 %result
cleanup:
  %exception = landingpad {ptr, i32} catch ptr null
  call void @clean()
  resume {ptr, i32} %exception
}

; The separate cleanup cannot justify resuming directly from the catch-all,
; even when a no-op cast hides the callee in IR.
define void @cast_resume() #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %next unwind label %catch
next:
  invoke void @may_throw() to label %normal unwind label %cleanup
normal:
  ret void
catch:
  %caught = landingpad {ptr, i32} catch ptr null
  %object = extractvalue {ptr, i32} %caught, 0
  %fn = bitcast ptr @_Unwind_Resume to ptr
  call void %fn(ptr %object)
  unreachable
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

; Instruction selection can fold this select into a direct resume call.
define void @folded_resume(i1 %cond) #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %next unwind label %catch
next:
  invoke void @may_throw() to label %normal unwind label %cleanup
normal:
  ret void
catch:
  %caught = landingpad {ptr, i32} catch ptr null
  %object = extractvalue {ptr, i32} %caught, 0
  %fn = select i1 %cond, ptr @_Unwind_Resume, ptr @_Unwind_Resume
  call void %fn(ptr %object)
  unreachable
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

; sspstrong alone does not generate a guard in this function.
define void @no_guard() sspstrong #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %normal unwind label %catch
normal:
  ret void
catch:
  %caught = landingpad {ptr, i32} catch ptr null
  call void @__stack_chk_fail()
  unreachable
}

; Even with a guard, the failure routine cannot prevent an earlier call
; in the same block from unwinding past this frame.
define void @unwind_before_failure() sspreq #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %normal unwind label %catch
normal:
  ret void
catch:
  %caught = landingpad {ptr, i32} catch ptr null
  call void @may_throw()
  call void @__stack_chk_fail() nounwind
  unreachable
}

define i32 @exception_filter() "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 0
cleanup:
  %exception = landingpad {ptr, i32} cleanup filter [0 x ptr] zeroinitializer
  call void @clean()
  resume {ptr, i32} %exception
}

define i32 @unknown_personality(i32 %result) "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" personality ptr @custom_personality {
  %slot = alloca i32, align 4
  store volatile i32 42, ptr %slot
  invoke void @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 %result
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

define i32 @stack_only(i32 %result) "zero-call-used-regs"="all" "zeroize-stack"="used" personality ptr @__gxx_personality_v0 {
  %slot = alloca i32, align 4
  store volatile i32 42, ptr %slot
  invoke void @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 %result
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

define i32 @flags_only(i32 %result) "zeroize-flags" personality ptr @__gxx_personality_v0 {
  %slot = alloca i32, align 4
  store volatile i32 42, ptr %slot
  invoke void @may_throw() to label %normal unwind label %cleanup
normal:
  ret i32 %result
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

attributes #0 = { "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" }
