; RUN: llc -mtriple=armv7-none-eabi -exception-model=dwarf -basic-block-sections=all \
; RUN:   -verify-machineinstrs -verify-cfiinstrs -filetype=obj %s -o %t
; RUN: llvm-dwarfdump --eh-frame %t | FileCheck %s

declare void @use(ptr)

; FP and LR are restored before clearing. The loop and tail must describe
; the allocated frame without referring to the slots being erased.
; CHECK-LABEL: FDE
; CHECK: CFA=R11+8: R11=[CFA-8], LR=[CFA-4]
; CHECK: CFA=SP+136{{$}}
; CHECK-LABEL: FDE
; CHECK: 0x0: CFA=SP+136{{$}}
; CHECK-LABEL: FDE
; CHECK: 0x0: CFA=SP+136{{$}}
; CHECK-NEXT: 0x4: CFA=SP{{$}}
define void @framed() uwtable(async) "frame-pointer"="all" "zeroize-stack"="used" {
  %p = alloca [128 x i8], align 8
  call void @use(ptr %p)
  ret void
}
