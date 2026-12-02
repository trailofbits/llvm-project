; RUN: llc -O0 -mtriple=aarch64-unknown-linux-gnu -verify-machineinstrs < %s | FileCheck %s
; RUN: llc -O2 -mtriple=aarch64-unknown-linux-gnu -verify-machineinstrs < %s | FileCheck %s --check-prefix=LAST

; The unwinder finds the continuation of a cleanup transfer as a return
; address in this function. A personality routine calls std::terminate for an
; address the call-site table does not cover, so the table has to reach the
; end of the function in every block layout.

declare i32 @__gxx_personality_v0(...)
declare void @may_throw()
declare void @sink(ptr)

; At -O0 the resume block is in front of the last invoke, and no call follows
; that invoke.
; CHECK-LABEL: late_invoke:
; CHECK: b .Lzeroize_resume_thunk
; CHECK: [[BEGIN:.Ltmp[0-9]+]]:
; CHECK-NEXT: bl may_throw
; CHECK-NEXT: [[END:.Ltmp[0-9]+]]:
; CHECK-NOT: bl
; CHECK: hint #0
; CHECK-NEXT: .Lzeroize_resume_{{[0-9]+}}:
; CHECK-NEXT: brk #0
; CHECK-NEXT: .Lfunc_end0:
; CHECK: .uleb128 [[END]]-[[BEGIN]]
; CHECK-NEXT: .uleb128
; CHECK-NEXT: .byte 0
; CHECK-NEXT: .uleb128 [[END]]-.Lfunc_begin0
; CHECK-NEXT: .uleb128 .Lfunc_end0-[[END]]
; CHECK-NEXT: .byte 0
; CHECK-NEXT: .byte 0
; CHECK-NEXT: .Lcst_end0:

; With the resume block last, the entry is emitted once.
; LAST-LABEL: late_invoke:
; LAST: .uleb128 .Lfunc_end0-[[END:.Ltmp[0-9]+]]
; LAST-NOT: .Lfunc_end0-
; LAST: .Lcst_end0:
define void @late_invoke() "zeroize-stack"="used" uwtable personality ptr @__gxx_personality_v0 {
entry:
  %buf = alloca [32 x i8], align 16
  call void @sink(ptr %buf)
  invoke void @may_throw() to label %ok unwind label %lpad
lpad:
  %e = landingpad { ptr, i32 } cleanup
  call void @sink(ptr %buf)
  resume { ptr, i32 } %e
ok:
  invoke void @may_throw() to label %done unwind label %lpad
done:
  ret void
}
