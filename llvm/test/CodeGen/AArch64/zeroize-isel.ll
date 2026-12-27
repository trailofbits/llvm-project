; DEFINE: %{inputs} = %S/../Inputs/zeroize-isel
; DEFINE: %{compile} = llc -mtriple=aarch64-linux-gnu -verify-machineinstrs -fast-isel=0
; DEFINE: %{dag} = %{compile} -global-isel=0
; DEFINE: %{gisel} = %{compile} -global-isel=1 -global-isel-abort=1

; RUN: %{dag} %{inputs}/cases.ll -o - | FileCheck %{inputs}/cases.ll --check-prefixes=CHECK,A64
; RUN: %{gisel} %{inputs}/cases.ll -o - | FileCheck %{inputs}/cases.ll --check-prefixes=CHECK,A64

; RUN: %{dag} %{inputs}/eh.ll -o - | FileCheck %{inputs}/eh.ll --check-prefixes=CHECK,A64
; RUN: %{gisel} %{inputs}/eh.ll -o - | FileCheck %{inputs}/eh.ll --check-prefixes=CHECK,A64

; RUN: %{dag} %s -o - | FileCheck %s
; RUN: %{gisel} %s -o - | FileCheck %s

; RUN: not %{dag} %{inputs}/invalid.ll -o /dev/null 2>&1 | FileCheck %{inputs}/invalid.ll
; RUN: not %{gisel} %{inputs}/invalid.ll -o /dev/null 2>&1 | FileCheck %{inputs}/invalid.ll

; RUN: not %{dag} %{inputs}/guaranteed.ll -o /dev/null 2>&1 | FileCheck %{inputs}/guaranteed.ll
; RUN: not %{gisel} %{inputs}/guaranteed.ll -o /dev/null 2>&1 | FileCheck %{inputs}/guaranteed.ll

; RUN: not %{dag} %{inputs}/musttail.ll -o /dev/null 2>&1 | FileCheck %{inputs}/musttail.ll
; RUN: not %{gisel} %{inputs}/musttail.ll -o /dev/null 2>&1 | FileCheck %{inputs}/musttail.ll

; Clear the scratch register clobbered by inline assembly before returning.
define void @barrier() "zeroize-flags" "zero-call-used-regs"="all-gpr" {
  call void asm sideeffect "nop", "~{x9},~{memory},~{cc}"() nounwind
  ret void
}

; CHECK-LABEL: barrier:
; CHECK: nop
; CHECK: mov x9, #0
; CHECK: msr NZCV, xzr
; CHECK: ret
