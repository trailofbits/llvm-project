; A convention that preserves an XMM register leaves the bits above it
; call-used. "all" clears them with a VEX move of the register to itself,
; which keeps the low 128 bits.

; RUN: llc -mtriple=x86_64-pc-windows-msvc -mattr=+avx -verify-machineinstrs < %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,WIN,AVX
; RUN: llc -mtriple=x86_64-pc-windows-msvc -mattr=+avx512f -verify-machineinstrs < %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,WIN,AVX
; RUN: llc -mtriple=x86_64-pc-windows-msvc -verify-machineinstrs < %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,WIN --implicit-check-not=vmovaps
; RUN: llc -mtriple=x86_64-pc-windows-msvc -mattr=+avx,+egpr -verify-machineinstrs < %s \
; RUN:   | FileCheck %s --check-prefix=V3
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+avx -verify-machineinstrs < %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,SYSV
; RUN: llc -mtriple=x86_64-pc-windows-msvc -mattr=+avx -filetype=obj < %s \
; RUN:   | llvm-objdump -d - | FileCheck %s --check-prefix=ENC
; RUN: llc -mtriple=x86_64-w64-windows-gnu -mattr=+avx -verify-machineinstrs \
; RUN:   -stop-after=prolog-epilog < %s | FileCheck %s --check-prefix=MIR

declare void @g(ptr)
declare i32 @__gxx_personality_seh0(...)

; A callee can fill the upper half of a register this function never names.
; Without AVX there are no bits above XMM, and System V preserves no vector
; register. The Windows unwinder recognizes an epilogue by its instructions,
; so the moves sit in front of it, where the frame is intact.
define i64 @all(i64 %x) "zero-call-used-regs"="all" {
; CHECK-LABEL: all:
; CHECK:      callq g
; AVX:        vmovaps %xmm6, %xmm6
; AVX-NEXT:   vmovaps %xmm7, %xmm7
; AVX-NEXT:   vmovaps %xmm8, %xmm8
; AVX-NEXT:   vmovaps %xmm9, %xmm9
; AVX-NEXT:   vmovaps %xmm10, %xmm10
; AVX-NEXT:   vmovaps %xmm11, %xmm11
; AVX-NEXT:   vmovaps %xmm12, %xmm12
; AVX-NEXT:   vmovaps %xmm13, %xmm13
; AVX-NEXT:   vmovaps %xmm14, %xmm14
; AVX-NEXT:   vmovaps %xmm15, %xmm15
; AVX-NEXT:   .seh_startepilogue
; WIN:        .seh_endepilogue
; WIN-NEXT:   retq
; SYSV:       vxorps %xmm15, %xmm15, %xmm15
; SYSV-NEXT:  retq
  %s = alloca i64
  call void @g(ptr %s)
  ret i64 %x
}

; The move is the VEX form: the legacy encoding would leave the upper bits.
; ENC-LABEL: <all>:
; ENC:       c5 f8 28 f6 {{ *}}vmovaps %xmm6, %xmm6
; ENC:       c4 41 78 28 ff {{ *}}vmovaps %xmm15, %xmm15
; ENC-NEXT:  addq $0x{{[0-9a-f]+}}, %rsp

; Unwind v1 reloads the saved XMM before its epilogue. In v3 the reload
; belongs to the epilogue and also zeroes the upper bits.
define i64 @saved(i64 %x) "zero-call-used-regs"="all" {
; CHECK-LABEL: saved:
; AVX:        vmovaps {{[0-9]+}}(%rsp), %xmm6
; AVX:        vmovaps %xmm6, %xmm6
; AVX:        .seh_startepilogue
; CHECK:      retq
; V3-LABEL:   saved:
; V3:         .seh_unwindversion 3
; V3:         vmovaps %xmm15, %xmm15
; V3-NEXT:    .seh_startepilogue
; V3:         vmovaps {{[0-9]+}}(%rsp), %xmm6
; V3:         .seh_endepilogue
; V3-NEXT:    retq
  %s = alloca i64
  call void @g(ptr %s)
  call void asm sideeffect "", "~{xmm6}"()
  ret i64 %x
}

; Other modes do not select state the function did not use.
define i64 @used(i64 %x) "zero-call-used-regs"="used" {
; CHECK-LABEL: used:
; CHECK-NOT:  vmovaps
; CHECK:      retq
  %s = alloca i64
  call void @g(ptr %s)
  ret i64 %x
}

define i64 @gpr(i64 %x) "zero-call-used-regs"="all-gpr" {
; CHECK-LABEL: gpr:
; CHECK-NOT:  vmovaps
; CHECK:      retq
  %s = alloca i64
  call void @g(ptr %s)
  ret i64 %x
}

; An empty or unrecognized value means "all".
define i64 @unrecognized(i64 %x) "zero-call-used-regs"="bogus" {
; CHECK-LABEL: unrecognized:
; AVX:        vmovaps %xmm6, %xmm6
; AVX:        vmovaps %xmm15, %xmm15
; AVX-NEXT:   .seh_startepilogue
; CHECK:      retq
  %s = alloca i64
  call void @g(ptr %s)
  ret i64 %x
}

define i64 @empty(i64 %x) "zero-call-used-regs" {
; CHECK-LABEL: empty:
; AVX:        vmovaps %xmm6, %xmm6
; AVX:        vmovaps %xmm15, %xmm15
; AVX-NEXT:   .seh_startepilogue
; CHECK:      retq
  %s = alloca i64
  call void @g(ptr %s)
  ret i64 %x
}

; An unwind resume has no epilogue, so a register the function saved is not
; reloaded and is dead there. The move does not read it. A register the
; function never saved still holds the caller's value.
define i64 @resume(i64 %x) "zero-call-used-regs"="all" personality ptr @__gxx_personality_seh0 {
; MIR-LABEL: name: resume
; MIR:       bb.{{[0-9]+}}.ok:
; MIR:         $xmm6 = VMOVAPSrr $xmm6, implicit-def $ymm6
; MIR:         $xmm7 = VMOVAPSrr $xmm7, implicit-def $ymm7
; MIR:         RET {{.*}}implicit $ymm6
; MIR:       bb.{{[0-9]+}}.lp (landing-pad):
; MIR:         $xmm6 = VMOVAPSrr undef $xmm6
; MIR-NEXT:    $xmm7 = VMOVAPSrr $xmm7
; MIR:         CALL64pcrel32 {{.*}}@_Unwind_Resume
entry:
  %s = alloca i64
  call void asm sideeffect "", "~{xmm6}"()
  invoke void @g(ptr %s) to label %ok unwind label %lp
ok:
  ret i64 %x
lp:
  %e = landingpad { ptr, i32 } cleanup
  call void @g(ptr null)
  resume { ptr, i32 } %e
}
