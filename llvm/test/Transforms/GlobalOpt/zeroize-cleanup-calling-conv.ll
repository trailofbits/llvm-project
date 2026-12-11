; REQUIRES: x86-registered-target
; RUN: opt -passes=globalopt -verify-each -S %s | FileCheck %s --check-prefixes=CHECK,FAST
; RUN: opt -passes=globalopt -verify-each -enable-coldcc-stress-test -S %s \
; RUN:   | FileCheck %s --check-prefixes=CHECK,COLD
; RUN: llvm-as %s -o %t.bc
; RUN: llvm-lto2 run %t.bc -save-temps -o %t.full -r=%t.bc,entry,plx \
; RUN:   -r=%t.bc,may_throw, -r=%t.bc,cleanup, -r=%t.bc,__gxx_personality_v0,
; RUN: llvm-dis %t.full.0.4.opt.bc -o - | FileCheck %s --check-prefix=LTO
; RUN: opt -module-summary %s -o %t.thin.bc
; RUN: llvm-lto2 run %t.thin.bc -save-temps -o %t.thin -r=%t.thin.bc,entry,plx \
; RUN:   -r=%t.thin.bc,may_throw, -r=%t.thin.bc,cleanup, -r=%t.thin.bc,__gxx_personality_v0,
; RUN: llvm-dis %t.thin.1.4.opt.bc -o - | FileCheck %s --check-prefix=LTO

; LTO-DAG: define internal void @protected_cleanup(){{.*}} #[[EH:[0-9]+]] personality ptr
; LTO-DAG: call void @protected_cleanup()
; LTO: attributes #[[EH]] = {
; LTO-SAME: "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }

; The GNU C++ stack-clearing cleanup uses the C calling convention. Local
; linkage and a direct call do not make a switch to an internal convention safe.

target datalayout = "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-f80:128-n8:16:32:64-S128"
target triple = "x86_64-unknown-linux-gnu"

declare i32 @__gxx_personality_v0(...)
declare void @may_throw()
declare void @cleanup() nounwind

; CHECK-LABEL: define internal void @protected_cleanup(
; CHECK-SAME: personality ptr @__gxx_personality_v0
; CHECK: resume { ptr, i32 }
define internal void @protected_cleanup() #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %done unwind label %unwind

done:
  ret void

unwind:
  %exception = landingpad { ptr, i32 } cleanup
  call void @cleanup()
  resume { ptr, i32 } %exception
}

; FAST-LABEL: define internal fastcc void @ordinary_cleanup(
; COLD-LABEL: define internal coldcc void @ordinary_cleanup(
define internal void @ordinary_cleanup() noinline personality ptr @__gxx_personality_v0 {
entry:
  invoke void @may_throw() to label %done unwind label %unwind

done:
  ret void

unwind:
  %exception = landingpad { ptr, i32 } cleanup
  call void @cleanup()
  resume { ptr, i32 } %exception
}

; CHECK-LABEL: define void @entry(
; CHECK: call void @protected_cleanup()
; FAST: call fastcc void @ordinary_cleanup()
; COLD: call coldcc void @ordinary_cleanup()
define void @entry() {
  call void @protected_cleanup()
  call void @ordinary_cleanup()
  ret void
}

attributes #0 = { noinline "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }
