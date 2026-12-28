; REQUIRES: aarch64-registered-target || x86-registered-target
; RUN: %if x86-registered-target %{ opt -mtriple=x86_64-linux-gnu -passes=globalopt -S %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,PLAIN,X86 %}
; RUN: %if x86-registered-target %{ opt -mtriple=x86_64-linux-gnu -mattr=+lvi-cfi -passes=globalopt -S %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,LVI %}
; RUN: %if x86-registered-target %{ opt -mtriple=x86_64-linux-gnu -mattr=+seses -passes=globalopt -S %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,LVI %}
; RUN: %if aarch64-registered-target %{ opt -mtriple=aarch64-linux-gnu -passes=globalopt -S %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,PLAIN,A64 %}

; Zeroizing functions with a hardened return keep the C convention.

declare void @callee()

; PLAIN: define internal fastcc void @protected()
; LVI: define internal void @protected()
define internal void @protected() #0 {
  call void @callee()
  ret void
}

; X86: define internal fastcc void @protected_signed()
; LVI: define internal void @protected_signed()
; A64: define internal void @protected_signed()
define internal void @protected_signed() #0 "sign-return-address"="non-leaf" {
  call void @callee()
  ret void
}

; X86: define internal fastcc void @protected_ptrauth()
; LVI: define internal void @protected_ptrauth()
; A64: define internal void @protected_ptrauth()
define internal void @protected_ptrauth() #0 "ptrauth-returns" {
  call void @callee()
  ret void
}

; PLAIN: define internal fastcc void @protected_unsigned()
; LVI: define internal void @protected_unsigned()
define internal void @protected_unsigned() #0 "sign-return-address"="none" {
  call void @callee()
  ret void
}

; Hardening alone does not block the change.
; CHECK: define internal fastcc void @ordinary_signed()
define internal void @ordinary_signed() noinline "sign-return-address"="all" {
  call void @callee()
  ret void
}

; CHECK-LABEL: define void @entry()
; PLAIN: call fastcc void @protected()
; LVI: call void @protected()
; X86: call fastcc void @protected_signed()
; LVI: call void @protected_signed()
; A64: call void @protected_signed()
; X86: call fastcc void @protected_ptrauth()
; LVI: call void @protected_ptrauth()
; A64: call void @protected_ptrauth()
; PLAIN: call fastcc void @protected_unsigned()
; LVI: call void @protected_unsigned()
; CHECK: call fastcc void @ordinary_signed()
define void @entry() {
  call void @protected()
  call void @protected_signed()
  call void @protected_ptrauth()
  call void @protected_unsigned()
  call void @ordinary_signed()
  ret void
}

attributes #0 = { noinline "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }
