; RUN: llc -mtriple=aarch64-linux-gnu -basic-block-sections=all \
; RUN:   -verify-machineinstrs -filetype=obj %s -o %t
; RUN: llvm-dwarfdump --eh-frame %t | FileCheck %s

declare void @use(ptr)

; The loop and tail start new FDEs after FP and LR have been restored.
; They still need the allocated frame's CFA and the signed LR state (reg34).
; Check the effective rows so no rule still refers to an erased save slot.
; CHECK-LABEL: FDE
; CHECK: CFA=W29+16: W29=[CFA-16], W30=[CFA-8], reg34=1
; CHECK: CFA=WSP+144: reg34=1{{$}}
; CHECK-LABEL: FDE
; CHECK: 0x0: CFA=WSP+144: reg34=1{{$}}
; CHECK-LABEL: FDE
; CHECK: 0x0: CFA=WSP+144: reg34=1{{$}}
; CHECK-NEXT: 0x4: CFA=WSP: reg34=1{{$}}
define void @signed_frame() uwtable(async) "frame-pointer"="all"
    "target-features"="+pauth" "sign-return-address"="all"
    "sign-return-address-key"="a_key" "zeroize-stack"="used" {
  %p = alloca [128 x i8], align 8
  call void @use(ptr %p)
  ret void
}

declare void @callee()

; A scalable spill needs the same vector-length-dependent CFA expression
; in all three sections, until the tail restores SP.
; CHECK-LABEL: FDE
; CHECK: CFA=[[EXPR:DW_OP_breg31 WSP.*DW_OP_bregx VG.*DW_OP_plus]]{{$}}
; CHECK-LABEL: FDE
; CHECK: 0x0: CFA=[[EXPR]]{{$}}
; CHECK-LABEL: FDE
; CHECK: 0x0: CFA=[[EXPR]]{{$}}
; CHECK-NEXT: 0x4: CFA=WSP{{$}}
define <vscale x 4 x i32> @scalable_spill(<vscale x 4 x i32> %x)
    uwtable(async) "target-features"="+sve" "zeroize-stack"="used" {
  call void @callee()
  ret <vscale x 4 x i32> %x
}
