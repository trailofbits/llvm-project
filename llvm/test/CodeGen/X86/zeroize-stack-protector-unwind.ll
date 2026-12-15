; RUN: split-file %s %t
; RUN: cat %t/common.ll %t/resume.ll %t/caught.ll > %t/both.ll
; RUN: cat %t/common.ll %t/caught.ll > %t/trap.ll
; RUN: llc -O0 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs %t/both.ll -o - | FileCheck %s
; RUN: llc -O2 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs %t/both.ll -o - | FileCheck %s
; RUN: llc -O2 -mtriple=x86_64-unknown-openbsd -mattr=+sahf -verify-machineinstrs %t/both.ll -o - | FileCheck %s --check-prefix=OPENBSD
; RUN: llc -O2 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -trap-unreachable -verify-machineinstrs %t/trap.ll -o - | FileCheck %s --check-prefix=TRAP
;
; The failure path of a stack protector check aborts and is not an exit to
; protect. A function with a personality must accept it as one without does.
; Both the return and the resume check the guard before the frame is cleared.
; CHECK-LABEL: cleanup_resume:
; CHECK: callq may_throw
; CHECK: %fs:40
; CHECK: jne [[FAIL:.LBB[0-9_]+]]
; CHECK: movq $0, (%rsp)
; CHECK: sahf
; CHECK: retq
; CHECK: %fs:40
; CHECK: jne [[FAIL]]
; CHECK: movq $0, (%rsp)
; CHECK: testl %eax, %eax
; CHECK-NEXT: sahf
; CHECK-NEXT: callq _Unwind_Resume
; CHECK: [[FAIL]]:
; CHECK-NOT: movq $0
; CHECK: callq __stack_chk_fail

; CHECK-LABEL: caught_return:
; CHECK: movq $0, (%rsp)
; CHECK: sahf
; CHECK: retq
; CHECK: callq __stack_chk_fail

; OPENBSD-LABEL: cleanup_resume:
; OPENBSD: callq _Unwind_Resume
; OPENBSD: callq __stack_smash_handler

; A trap may follow the non-returning call. The resume protocol does not
; support a trap after _Unwind_Resume, so only the caught return is checked.
; TRAP-LABEL: caught_return:
; TRAP: sahf
; TRAP: retq
; TRAP: callq __stack_chk_fail
; TRAP-NEXT: ud2

;--- common.ll

declare i32 @__gxx_personality_v0(...)
declare void @may_throw(ptr)
declare void @clean()
declare ptr @__cxa_begin_catch(ptr) nounwind
declare void @__cxa_end_catch() nounwind

;--- resume.ll

define i32 @cleanup_resume(i32 %result) #0 personality ptr @__gxx_personality_v0 {
  %buffer = alloca [8 x i8], align 1
  invoke void @may_throw(ptr %buffer) to label %normal unwind label %cleanup
normal:
  ret i32 %result
cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

attributes #0 = { sspreq uwtable "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" }

;--- caught.ll

define i32 @caught_return(i32 %result) #1 personality ptr @__gxx_personality_v0 {
  %buffer = alloca [8 x i8], align 1
  invoke void @may_throw(ptr %buffer) to label %normal unwind label %catch
normal:
  ret i32 %result
catch:
  %exception = landingpad {ptr, i32} catch ptr null
  %object = extractvalue {ptr, i32} %exception, 0
  %caught = call ptr @__cxa_begin_catch(ptr %object)
  call void @__cxa_end_catch()
  ret i32 37
}

attributes #1 = { sspstrong uwtable "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" }
