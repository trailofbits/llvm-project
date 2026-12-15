; RUN: split-file %s %t
; RUN: llc -mtriple=aarch64-linux-gnu -O2 -verify-machineinstrs < %t/barrier.ll | FileCheck %s
; RUN: llc -mtriple=aarch64-linux-gnu -O0 -verify-machineinstrs < %t/barrier.ll | FileCheck %s
; RUN: llc -mtriple=aarch64-linux-gnu -global-isel -global-isel-abort=1 \
; RUN:   -verify-machineinstrs < %t/barrier.ll | FileCheck %s
; RUN: not llc -mtriple=aarch64-linux-gnu < %t/opaque.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=TERMINAL
; RUN: not llc -mtriple=aarch64-linux-gnu < %t/typed-catch.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=UNWIND
; RUN: not llc -mtriple=aarch64-linux-gnu -global-isel -global-isel-abort=1 \
; RUN:   < %t/typed-catch.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=UNWIND
; RUN: not llc -mtriple=aarch64-linux-gnu < %t/catch-all-c.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=UNWIND

;--- barrier.ll

; An empty template emits no instruction and cannot leave the function. It is
; not an opaque exit when a trap or a non-returning call ends the block.
; CHECK-LABEL: barrier_then_trap:
; CHECK: msr NZCV, xzr
; CHECK: brk #0x1
; CHECK-LABEL: barrier_then_noreturn:
; CHECK: stp xzr, xzr, [x9]
; CHECK: bl abort

declare void @llvm.trap()
declare void @abort() noreturn nounwind

define void @barrier_then_trap() "zeroize-flags" {
  call void asm sideeffect "", "~{memory}"()
  call void @llvm.trap()
  unreachable
}

define void @barrier_then_noreturn() "zeroize-stack"="used" {
  %slot = alloca i32, align 4
  store volatile i32 42, ptr %slot
  call void asm sideeffect "", "~{memory}"()
  call void @abort()
  unreachable
}

;--- opaque.ll

; A later empty template does not hide the assembly that can leave.
; TERMINAL: error: {{.*}}cannot enforce function-exit clearing: inline assembly may leave without a compiler-visible exit

declare void @llvm.trap()

define void @opaque_then_barrier() "zeroize-flags" {
  call void asm sideeffect "b external_exit", "~{memory}"()
  call void asm sideeffect "", "~{memory}"()
  call void @llvm.trap()
  unreachable
}

;--- typed-catch.ll

; UNWIND: error: {{.*}}cannot enforce function-exit clearing: unwinding inline assembly has no compiler-visible cleanup edge

declare i32 @__gxx_personality_v0(...)
@_ZTIi = external constant ptr

define i32 @unwind_past_typed_catch(i32 %result) "zeroize-stack"="used" personality ptr @__gxx_personality_v0 {
  %slot = alloca i32, align 4
  store volatile i32 42, ptr %slot
  invoke void asm sideeffect unwind "nop", "~{memory}"()
      to label %normal unwind label %catch

normal:
  ret i32 %result

catch:
  %exception = landingpad {ptr, i32} catch ptr @_ZTIi
  ret i32 0
}

;--- catch-all-c.ll

; Only the C++ personality is known to enter a catch-all for every exception.

declare i32 @__gcc_personality_v0(...)

define i32 @catch_all_other_personality(i32 %result) "zeroize-stack"="used" personality ptr @__gcc_personality_v0 {
  %slot = alloca i32, align 4
  store volatile i32 42, ptr %slot
  invoke void asm sideeffect unwind "nop", "~{memory}"()
      to label %normal unwind label %catch

normal:
  ret i32 %result

catch:
  %exception = landingpad {ptr, i32} catch ptr null
  ret i32 0
}
