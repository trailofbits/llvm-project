; Thumb-1 reaches a high register only through a copy. Copy propagation
; deletes a copy whose destination nothing reads when it is told to treat
; target copies as copies. A register clear is read at its exit, and a
; restored callee-saved register is marked as part of the epilogue.

; RUN: llc -mtriple=thumbv6m-none-eabi -verify-machineinstrs < %s | FileCheck %s
; RUN: llc -mtriple=thumbv6m-none-eabi -mcp-use-is-copy-instr -verify-machineinstrs < %s | FileCheck %s
; RUN: llc -mtriple=thumbv6m-none-eabi -stop-after=prolog-epilog < %s \
; RUN:   | llc -mtriple=thumbv6m-none-eabi -x mir -run-pass=machine-cp -mcp-use-is-copy-instr -verify-machineinstrs -o - \
; RUN:   | FileCheck %s --check-prefix=MIR

declare void @use(ptr)

; The register clear copies one zero into the other registers.
; CHECK-LABEL: clear:
; CHECK:       adds r0, r0, r1
; CHECK-NEXT:  movs r1, #0
; CHECK-NEXT:  mov r2, r1
; CHECK-NEXT:  mov r3, r1
; CHECK-NEXT:  mov r12, r1
; CHECK-NEXT:  bx lr
; MIR-LABEL: name: clear
; MIR:      $r12 = tMOVr $r1, 14 /* CC::al */, $noreg
; MIR-NEXT: tBX_RET 14 /* CC::al */, $noreg, implicit $r0, implicit $r1, implicit $r2, implicit $r3, implicit $r12
define i32 @clear(i32 %a, i32 %b) "zero-call-used-regs"="all-gpr" {
  %r = add i32 %a, %b
  ret i32 %r
}

; The stack clear reloads the return address and the high callee-saved
; registers through a low register before it erases their slots. A low
; register is loaded directly.
; CHECK-LABEL: restore:
; CHECK:       bl use
; CHECK:       ldr r2, [r1]
; CHECK-NEXT:  mov lr, r2
; CHECK:       ldr r4, [r1]
; CHECK:       ldr r2, [r1]
; CHECK-NEXT:  mov r10, r2
; CHECK:       ldr r2, [r1]
; CHECK-NEXT:  mov r8, r2
; CHECK:       str r2, [r1, #52]
; CHECK:       bx lr
; MIR-LABEL: name: restore
; MIR:      $r2 = frame-destroy tLDRi $r1, 0
; MIR-NEXT: $lr = frame-destroy tMOVr $r2, 14 /* CC::al */, $noreg
; MIR:      $r4 = frame-destroy tLDRi $r1, 0
; MIR:      $r10 = frame-destroy tMOVr $r2, 14 /* CC::al */, $noreg
; MIR:      $r8 = frame-destroy tMOVr $r2, 14 /* CC::al */, $noreg
; The exit names no restored register.
; MIR:      tBX_RET 14 /* CC::al */, $noreg, implicit $r0, implicit $r1, implicit $r2{{$}}
define i32 @restore(i32 %a) "zeroize-stack"="used" {
  %buf = alloca [40 x i8]
  call void asm sideeffect "", "~{r8},~{r10}"()
  call void @use(ptr %buf)
  ret i32 %a
}

; The loop form restores in a block that falls through to the loop.
; CHECK-LABEL: restore_loop:
; CHECK:       ldr r2, [r1]
; CHECK-NEXT:  mov lr, r2
; CHECK:       ldr r2, [r1]
; CHECK-NEXT:  mov r9, r2
; CHECK:       bne
; CHECK:       bx lr
define i32 @restore_loop(i32 %a) "zeroize-stack"="used" {
  %buf = alloca [400 x i8]
  call void asm sideeffect "", "~{r9}"()
  call void @use(ptr %buf)
  ret i32 %a
}

; Without stack clearing the epilogue pops, and there is no copy to keep.
; CHECK-LABEL: plain:
; CHECK-NOT:   mov lr,
; CHECK:       pop {r4, pc}
define i32 @plain(i32 %a) {
  %buf = alloca [40 x i8]
  call void @use(ptr %buf)
  ret i32 %a
}
