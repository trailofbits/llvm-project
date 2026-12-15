; RUN: split-file %s %t
; RUN: llc -mtriple=x86_64-linux-gnu -mattr=+sahf -O2 -verify-machineinstrs < %t/valid.ll | FileCheck %s --check-prefix=ASM
; RUN: llc -mtriple=x86_64-linux-gnu -mattr=+sahf -O0 -verify-machineinstrs < %t/goto.ll | FileCheck %s --check-prefix=GOTO
; RUN: llc -mtriple=x86_64-linux-gnu -mattr=+sahf -O0 -verify-machineinstrs < %t/invoke.ll | FileCheck %s --check-prefix=INVOKE
; RUN: not llc -mtriple=x86_64-linux-gnu < %t/sp.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=SP
; RUN: not llc -mtriple=x86_64-linux-gnu < %t/unwind.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=UNWIND
; RUN: not llc -mtriple=x86_64-linux-gnu < %t/unrelated-invoke.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=UNWIND
; RUN: not llc -mtriple=x86_64-linux-gnu -O2 < %t/typed-catch.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=UNWIND
; RUN: not llc -mtriple=x86_64-linux-gnu -O0 < %t/typed-catch.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=UNWIND
; RUN: not llc -mtriple=x86_64-linux-gnu < %t/filter.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=UNWIND
; RUN: llc -mtriple=x86_64-linux-gnu -mattr=+sahf -O2 -verify-machineinstrs < %t/catch-all.ll | FileCheck %s --check-prefix=CATCHALL
; RUN: not llc -mtriple=x86_64-linux-gnu < %t/terminal.ll -o /dev/null 2>&1 | FileCheck %s --check-prefix=TERMINAL

; RUN: llc -mtriple=x86_64-linux-gnu -mattr=+sahf -O2 -fast-isel=false \
; RUN:   -verify-machineinstrs < %t/nounwind.ll | FileCheck %s --check-prefix=NOUNWIND
; RUN: llc -mtriple=x86_64-linux-gnu -mattr=+sahf -O0 -fast-isel -fast-isel-abort=1 \
; RUN:   -verify-machineinstrs < %t/nounwind.ll | FileCheck %s --check-prefix=NOUNWIND

;--- valid.ll

; A tied output remains live and the asm-only GPR and condition code state
; are still cleared. The memory clobber does not replace the ordinary wipe.
; ASM-LABEL: declared_effects:
; ASM: movl $17, %r10d
; ASM: mov{{[lq]}} $0, {{-?[0-9]+}}(%rsp)
; ASM: xorl %r10d, %r10d
; ASM: sahf
; ASM: retq

define i32 @declared_effects(i32 %x) #0 {
  %slot = alloca i32, align 4
  %r = call i32 asm sideeffect "movl $$17, %r10d; addl $$1, $0", "=r,0,~{r10},~{flags},~{memory}"(i32 %x)
  store volatile i32 %r, ptr %slot
  ret i32 %r
}

attributes #0 = { "zero-call-used-regs"="used-gpr" "zeroize-flags" "zeroize-stack"="used" }

;--- goto.ll

; Both CFG exits after an asm goto must pass through flags clearing.
; GOTO-LABEL: visible_successors:
; GOTO: js
; GOTO: sahf
; GOTO: retq
; GOTO: sahf
; GOTO: retq

define i32 @visible_successors(i32 %x) "zeroize-flags" {
entry:
  callbr void asm sideeffect "testl $0, $0; js ${1:l}", "r,!i,~{flags},~{memory}"(i32 %x) to label %fallthrough [label %alternate]

fallthrough:
  ret i32 1

alternate:
  ret i32 2
}

;--- invoke.ll

; An invoke keeps the EH successor visible and the established cleanup
; protocol erases the frame before resuming the exception.
; INVOKE-LABEL: visible_cleanup:
; INVOKE: sahf
; INVOKE: retq
; INVOKE: movq $0, (%rsp)
; INVOKE: sahf
; INVOKE: callq _Unwind_Resume

declare i32 @__gxx_personality_v0(...)
declare void @clean()

define i32 @visible_cleanup(i32 %result) #0 personality ptr @__gxx_personality_v0 {
  %slot = alloca i32, align 4
  store volatile i32 42, ptr %slot
  invoke void asm sideeffect unwind "nop", "~{memory}"()
      to label %normal unwind label %cleanup

normal:
  ret i32 %result

cleanup:
  %exception = landingpad {ptr, i32} cleanup
  call void @clean()
  resume {ptr, i32} %exception
}

attributes #0 = { "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }

;--- sp.ll

; An alias of the stack pointer still invalidates the frame contract.
; SP: error: {{.*}}cannot enforce function-exit clearing: inline assembly writes the stack pointer

define void @stack_pointer_alias() "zeroize-stack"="used" {
  call void asm sideeffect "", "~{esp}"()
  ret void
}

;--- unwind.ll

; UNWIND: error: {{.*}}cannot enforce function-exit clearing: unwinding inline assembly has no compiler-visible cleanup edge

define void @unwind_without_cleanup() "zeroize-flags" {
  call void asm sideeffect unwind "", ""()
  ret void
}

;--- unrelated-invoke.ll

declare i32 @__gxx_personality_v0(...)
declare void @may_throw()

define void @unwind_before_unrelated_invoke() #0 personality ptr @__gxx_personality_v0 {
  call void asm sideeffect unwind "", ""()
  invoke void @may_throw() to label %normal unwind label %cleanup

normal:
  ret void

cleanup:
  %exception = landingpad {ptr, i32} cleanup
  resume {ptr, i32} %exception
}

attributes #0 = { "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }

;--- typed-catch.ll

; A typed catch has an EH edge, but an exception of another type passes the
; frame without entering the landing pad.

declare i32 @__gxx_personality_v0(...)
@_ZTIi = external constant ptr

define i32 @unwind_past_typed_catch(i32 %result) #0 personality ptr @__gxx_personality_v0 {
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

attributes #0 = { "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }

;--- filter.ll

declare i32 @__gxx_personality_v0(...)
@_ZTIi = external constant ptr

define i32 @unwind_past_filter(i32 %result) #0 personality ptr @__gxx_personality_v0 {
  %slot = alloca i32, align 4
  store volatile i32 42, ptr %slot
  invoke void asm sideeffect unwind "nop", "~{memory}"()
      to label %normal unwind label %filter

normal:
  ret i32 %result

filter:
  %exception = landingpad {ptr, i32} filter [1 x ptr] [ptr @_ZTIi]
  ret i32 0
}

attributes #0 = { "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }

;--- catch-all.ll

; The C++ personality enters a catch-all for every exception, so the handler
; leaves through the cleared return.
; CATCHALL-LABEL: unwind_into_catch_all:
; CATCHALL: movl $0, -4(%rsp)
; CATCHALL: sahf
; CATCHALL: retq
; CATCHALL: # %catch
; CATCHALL: jmp

declare i32 @__gxx_personality_v0(...)
@_ZTIi = external constant ptr

define i32 @unwind_into_catch_all(i32 %result) #0 personality ptr @__gxx_personality_v0 {
  %slot = alloca i32, align 4
  store volatile i32 42, ptr %slot
  invoke void asm sideeffect unwind "nop", "~{memory}"()
      to label %normal unwind label %catch

normal:
  ret i32 %result

catch:
  %exception = landingpad {ptr, i32} catch ptr @_ZTIi catch ptr null
  ret i32 0
}

attributes #0 = { "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }

;--- nounwind.ll

; NOUNWIND-LABEL: nounwind_asm:
; NOUNWIND: sahf
; NOUNWIND-NEXT: retq

define void @nounwind_asm() "zeroize-flags" {
  call void asm sideeffect unwind "", ""() nounwind
  ret void
}

;--- terminal.ll

; TERMINAL: error: {{.*}}cannot enforce function-exit clearing: inline assembly may leave without a compiler-visible exit

define void @terminal_asm() "zeroize-flags" {
  call void asm sideeffect "jmp external_exit", "~{memory}"()
  unreachable
}
