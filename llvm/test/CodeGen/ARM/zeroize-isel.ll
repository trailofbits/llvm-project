; DEFINE: %{inputs} = %S/../Inputs/zeroize-isel
; DEFINE: %{compile} = llc -verify-machineinstrs -fast-isel=0
; DEFINE: %{dag} = %{compile} -global-isel=0
; DEFINE: %{gisel} = %{compile} -global-isel=1 -global-isel-abort=1
; DEFINE: %{arm_dag} = %{dag} -mtriple=armv7-linux-gnueabihf
; DEFINE: %{arm_gisel} = %{gisel} -mtriple=armv7-linux-gnueabihf
; DEFINE: %{thumb_dag} = %{dag} -mtriple=thumbv7-linux-gnueabihf
; DEFINE: %{thumb_gisel} = %{gisel} -mtriple=thumbv7-linux-gnueabihf

; RUN: %{arm_dag} %{inputs}/cases.ll -o - | FileCheck %{inputs}/cases.ll --check-prefixes=CHECK,ARM
; RUN: %{thumb_dag} %{inputs}/cases.ll -o - | FileCheck %{inputs}/cases.ll --check-prefixes=CHECK,ARM
; RUN: %{arm_gisel} %{inputs}/cases.ll -o - | FileCheck %{inputs}/cases.ll --check-prefixes=CHECK,ARM
; RUN: %{thumb_gisel} %{inputs}/cases.ll -o - | FileCheck %{inputs}/cases.ll --check-prefixes=CHECK,ARM

; RUN: not %{arm_dag} %{inputs}/guaranteed.ll -o /dev/null 2>&1 | FileCheck %{inputs}/guaranteed.ll
; RUN: not %{thumb_dag} %{inputs}/guaranteed.ll -o /dev/null 2>&1 | FileCheck %{inputs}/guaranteed.ll
; RUN: not %{arm_gisel} %{inputs}/guaranteed.ll -o /dev/null 2>&1 | FileCheck %{inputs}/guaranteed.ll
; RUN: not %{thumb_gisel} %{inputs}/guaranteed.ll -o /dev/null 2>&1 | FileCheck %{inputs}/guaranteed.ll

; RUN: not %{arm_dag} %{inputs}/musttail.ll -o /dev/null 2>&1 | FileCheck %{inputs}/musttail.ll
; RUN: not %{thumb_dag} %{inputs}/musttail.ll -o /dev/null 2>&1 | FileCheck %{inputs}/musttail.ll

; These inputs require GlobalISel fallback. Exercise SelectionDAG directly.
; RUN: %{arm_dag} %{inputs}/eh.ll -o - | FileCheck %{inputs}/eh.ll --check-prefixes=CHECK,ARM
; RUN: %{thumb_dag} %{inputs}/eh.ll -o - | FileCheck %{inputs}/eh.ll --check-prefixes=CHECK,ARM
; RUN: %{arm_dag} %s -o - | FileCheck %s
; RUN: %{thumb_dag} %s -o - | FileCheck %s
; RUN: not %{arm_dag} %{inputs}/invalid.ll -o /dev/null 2>&1 | FileCheck %{inputs}/invalid.ll
; RUN: not %{thumb_dag} %{inputs}/invalid.ll -o /dev/null 2>&1 | FileCheck %{inputs}/invalid.ll

; Clear the scratch register clobbered by inline assembly before returning.
define void @barrier() "zeroize-flags" "zero-call-used-regs"="all-gpr" {
  call void asm sideeffect "nop", "~{r12},~{memory},~{cc}"() nounwind
  ret void
}

; CHECK-LABEL: barrier:
; CHECK: nop
; CHECK: mov{{([.]w)?}} r12, #0
; CHECK: msr APSR_nzcvq,
; CHECK: bx lr
