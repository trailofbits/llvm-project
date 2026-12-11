; RUN: not llc -mtriple=x86_64-pc-windows-msvc -verify-machineinstrs -o %t %s 2>&1 | FileCheck %s
;
; The stack adjustment exceeds a signed 32-bit immediate. Its scratch register
; cannot be cleared ahead of the epilogue and remain zero at the return.
; CHECK: error: {{.*}}in function large_frame {{.*}} clearing the call-used registers reached 'EAX', which the Windows epilogue uses or defines

declare void @consume(ptr)

define void @large_frame() "zero-call-used-regs"="all-gpr" {
  %p = alloca [3000000000 x i8], align 16
  call void @consume(ptr %p)
  ret void
}
