; RUN: llc -mtriple=x86_64-pc-windows-msvc -mattr=+avx -verify-machineinstrs < %s \
; RUN:   | FileCheck %s --implicit-check-not="vmovaps %xmm6, %xmm6"

; Clearing the bits above a preserved XMM register must leave alone a
; register whose wider form the exit passes on.
define void @wide_exit(<4 x double> %v) "zero-call-used-regs"="all" {
; CHECK-LABEL: wide_exit:
; CHECK:      vmovaps (%rcx), %ymm6
; CHECK:      vmovaps %xmm7, %xmm7
; CHECK:      vmovaps %xmm15, %xmm15
; CHECK-NEXT: #APP
; CHECK-NEXT: jmp somewhere
  call void asm sideeffect "jmp somewhere", "{ymm6}"(<4 x double> %v)
  unreachable
}
