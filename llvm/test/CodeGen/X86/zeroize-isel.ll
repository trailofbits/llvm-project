; DEFINE: %{inputs} = %S/../Inputs/zeroize-isel
; DEFINE: %{compile} = llc -mtriple=x86_64-linux-gnu -mattr=+sahf -verify-machineinstrs -fast-isel=0
; DEFINE: %{dag} = %{compile} -global-isel=0
; DEFINE: %{gisel} = %{compile} -global-isel=1 -global-isel-abort=1

; RUN: %{dag} %{inputs}/cases.ll -o - | FileCheck %{inputs}/cases.ll --check-prefixes=CHECK,X86
; RUN: %{gisel} %{inputs}/cases.ll -o - | FileCheck %{inputs}/cases.ll --check-prefixes=CHECK,X86

; RUN: %{dag} %{inputs}/eh.ll -o - | FileCheck %{inputs}/eh.ll --check-prefixes=CHECK,X86
; RUN: %{gisel} %{inputs}/eh.ll -o - | FileCheck %{inputs}/eh.ll --check-prefixes=CHECK,X86

; RUN: not %{dag} %{inputs}/musttail.ll -o /dev/null 2>&1 | FileCheck %{inputs}/musttail.ll

; These inputs require GlobalISel fallback. Exercise SelectionDAG directly.
; RUN: %{dag} %s -o - | FileCheck %s
; RUN: not %{dag} %{inputs}/invalid.ll -o /dev/null 2>&1 | FileCheck %{inputs}/invalid.ll
; RUN: not %{dag} %{inputs}/guaranteed.ll -o /dev/null 2>&1 | FileCheck %{inputs}/guaranteed.ll

; Clear the scratch register clobbered by inline assembly before returning.
define void @barrier() "zeroize-flags" "zero-call-used-regs"="all-gpr" {
  call void asm sideeffect "nop", "~{r11},~{memory},~{cc}"() nounwind
  ret void
}

; CHECK-LABEL: barrier:
; CHECK: nop
; CHECK: xorl %r11d, %r11d
; CHECK: sahf
; CHECK: retq
