; The Windows and Darwin C conventions preserve D8 to D15 like base AAPCS64,
; so the upper lanes of V8 to V15 are call-used there too and "all" clears
; them. GEN is the syntax Windows and Linux share.

; RUN: llc -mtriple=aarch64-pc-windows-msvc -verify-machineinstrs < %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,GEN,WIN
; RUN: llc -mtriple=aarch64-pc-windows-msvc -stop-after=prolog-epilog \
; RUN:   -verify-machineinstrs < %s | FileCheck %s --check-prefix=PEI
; RUN: llc -mtriple=aarch64-pc-windows-msvc -mattr=-neon -verify-machineinstrs \
; RUN:   < %s | FileCheck %s --check-prefix=SCALAR
; RUN: llc -mtriple=arm64-apple-macosx -verify-machineinstrs < %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,DARWIN
; RUN: llc -mtriple=arm64e-apple-darwin -verify-machineinstrs < %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,DARWIN
; RUN: llc -mtriple=aarch64-unknown-linux-gnu -verify-machineinstrs < %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,GEN,ELF
; RUN: llc -mtriple=aarch64-pc-windows-msvc -filetype=obj < %s -o %t.o
; RUN: llvm-objdump -d --no-show-raw-insn %t.o | FileCheck %s --check-prefix=OBJ
; RUN: llvm-readobj --unwind %t.o | FileCheck %s --check-prefix=UNWIND

declare void @g(ptr)

; On Windows the lane clears sit in front of the epilogue. The volatile
; clears after the restore each have an unwind nop before the return.
define i64 @all(i64 %x) "zero-call-used-regs"="all" {
; CHECK-LABEL: all:
; CHECK:        bl {{_?}}g
; GEN:          mov v8.d[1], xzr
; GEN:          mov v9.d[1], xzr
; GEN:          mov v10.d[1], xzr
; GEN:          mov v11.d[1], xzr
; GEN:          mov v12.d[1], xzr
; GEN:          mov v13.d[1], xzr
; GEN:          mov v14.d[1], xzr
; GEN:          mov v15.d[1], xzr
; WIN:          .seh_startepilogue
; WIN-NOT:      .d[1], xzr
; WIN:          .seh_nop
; WIN-NOT:      .d[1], xzr
; WIN:          .seh_endepilogue
; WIN-NEXT:     ret
; PEI-LABEL:   name: all
; PEI:         RET_ReallyLR
; PEI-SAME:    implicit $q8, implicit $q9, implicit $q10, implicit $q11,
; PEI-SAME:    implicit $q12, implicit $q13, implicit $q14, implicit $q15
; SCALAR-LABEL: all:
; SCALAR:       fmov v8.d[1], xzr
; SCALAR:       fmov v15.d[1], xzr
; SCALAR:       .seh_startepilogue
; ELF:          ret
; DARWIN:       mov.d v8[1], xzr
; DARWIN:       mov.d v9[1], xzr
; DARWIN:       mov.d v10[1], xzr
; DARWIN:       mov.d v11[1], xzr
; DARWIN:       mov.d v12[1], xzr
; DARWIN:       mov.d v13[1], xzr
; DARWIN:       mov.d v14[1], xzr
; DARWIN:       mov.d v15[1], xzr
; DARWIN:       ret
; OBJ-LABEL:   <all>:
; OBJ:          ldp x19, x30, [sp, #0x10]
; OBJ-NEXT:     add sp, sp, #0x20
; OBJ-COUNT-41: {{movi?}}
; OBJ-NEXT:     ret
; UNWIND:       Function: all
; UNWIND:       EpiloguePacked: Yes
; UNWIND:       Epilogue [
; UNWIND-NEXT:    0xd602 {{.*}} ldp x19, lr, [sp, #16]
; UNWIND-NEXT:    0x02 {{.*}} add sp, #32
; UNWIND-COUNT-41: 0xe3 {{.*}} nop
; UNWIND-NEXT:    0xe4 {{.*}} end
  %s = alloca i64
  call void @g(ptr %s)
  ret i64 %x
}

; The low half is restored before its upper lane is cleared. On Windows the
; reload is part of the epilogue and zeroes the lane itself.
define double @saved(double %x) "zero-call-used-regs"="all" {
; CHECK-LABEL: saved:
; WIN-NOT:      mov v8.d[1], xzr
; GEN:          ldr d8, [sp
; ELF:          mov v8.d[1], xzr
; DARWIN:       ldp d9, d8, [sp
; DARWIN:       mov.d v8[1], xzr
; CHECK:        ret
  %s = alloca i64
  call void @g(ptr %s)
  call void asm sideeffect "", "~{d8}"()
  ret double %x
}

; The fast convention preserves the same registers. GlobalOpt gives it to an
; internal function, so the clear must not depend on the C convention.
define fastcc i64 @fast(i64 %x) "zero-call-used-regs"="all" {
; CHECK-LABEL: fast:
; CHECK:        bl {{_?}}g
; GEN:          mov v8.d[1], xzr
; GEN:          mov v15.d[1], xzr
; WIN:          .seh_startepilogue
; GEN:          ret
; DARWIN:       mov.d v8[1], xzr
; DARWIN:       mov.d v15[1], xzr
; DARWIN:       ret
  %s = alloca i64
  call void @g(ptr %s)
  ret i64 %x
}

define i64 @gpr(i64 %x) "zero-call-used-regs"="all-gpr" {
; CHECK-LABEL: gpr:
; CHECK-NOT:    xzr
; CHECK:        ret
  %s = alloca i64
  call void @g(ptr %s)
  ret i64 %x
}

; A function whose only clear would be a lane clear keeps an epilogue that the
; unwind record describes up to the return.
define void @unwind() uwtable "zero-call-used-regs"="used" {
; OBJ-LABEL: <unwind>:
; OBJ-NEXT:    str d8, [sp, #-0x10]!
; OBJ-NEXT:    ldr d8, [sp], #0x10
; OBJ-NEXT:    ret
; UNWIND:      Function: unwind
; UNWIND:      FunctionLength: 12
; UNWIND:      EpiloguePacked: Yes
; UNWIND:      EpilogueOffset: 0
  call void asm sideeffect "", "~{v8}"()
  ret void
}
