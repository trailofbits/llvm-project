; RUN: split-file %s %t
; RUN: llc -mtriple=aarch64-linux-gnu -basic-block-sections=%t/loop \
; RUN:   -verify-machineinstrs -filetype=obj %t/test.ll -o %t/loop.o
; RUN: llvm-objdump -dr --no-show-raw-insn %t/loop.o > %t/loop.dump
; RUN: llvm-dwarfdump --eh-frame %t/loop.o >> %t/loop.dump
; RUN: FileCheck %s --check-prefixes=CHECK,LOOP < %t/loop.dump
; RUN: llc -mtriple=aarch64-linux-gnu -basic-block-sections=%t/tail \
; RUN:   -verify-machineinstrs -filetype=obj %t/test.ll -o %t/tail.o
; RUN: llvm-objdump -dr --no-show-raw-insn %t/tail.o > %t/tail.dump
; RUN: llvm-dwarfdump --eh-frame %t/tail.o >> %t/tail.dump
; RUN: FileCheck %s --check-prefixes=CHECK,TAIL < %t/tail.dump

; Start the second section with the clearing loop or its tail. The call
; follows RETAA in layout but executes with the frame and signed LR intact.
; Replaying the prologue twice would toggle the signing state (reg34) off.
; CHECK-LABEL: <signed_exits.__part.1>:
; LOOP-NEXT: 0: stp xzr, xzr,
; TAIL-NEXT: 0: mov sp,
; CHECK: retaa
; CHECK-NEXT: [[CALL:[0-9a-f]+]]: bl
; CHECK-NEXT: R_AARCH64_CALL26 cold
; CHECK-LABEL: FDE cie=
; CHECK-LABEL: FDE cie=
; CHECK: 0x0: CFA=WSP+144: reg34=1{{$}}
; CHECK-NEXT: 0x{{[0-9a-f]+}}: CFA=WSP: reg34=1{{$}}
; CHECK-NEXT: 0x[[CALL]]: CFA=W29+16: W29=[CFA-16], W30=[CFA-8], reg34=1{{$}}

;--- loop
v1
f signed_exits
c 0 1
c 3 4 2

;--- tail
v1
f signed_exits
c 0 1 3
c 4 2

;--- test.ll
declare void @cold()
define void @signed_exits(i1 %cond) uwtable(async) "frame-pointer"="all"
    "target-features"="+pauth" "sign-return-address"="all"
    "sign-return-address-key"="a_key" "zeroize-stack"="used" {
entry:
  %p = alloca [128 x i8], align 16
  store volatile i32 0, ptr %p
  br i1 %cond, label %early, label %late

early:
  ret void

late:
  call void @cold()
  ret void
}
