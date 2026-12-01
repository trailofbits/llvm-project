; The target declares, per register, whether it can clear what a mode selects.
; MMX without x87 has registers that can be written and no instruction that
; clears them. A mode that selects them is rejected before any step is
; emitted; a mode that does not is unaffected on the same subtarget.

; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf,+mmx,-x87 \
; RUN:   -pei-print-clearing-sequence %s -o /dev/null 2>&1 | FileCheck %s
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf,+mmx \
; RUN:   -pei-print-clearing-sequence %s -o /dev/null 2>&1 \
; RUN:   | FileCheck %s --check-prefix=X87

declare void @g(ptr)

; The stack step would run first. It is not emitted, and the registers are
; reported once for the function, not once per exit.
; CHECK:      clearing sequence for function 'all':
; CHECK-NEXT: error: {{.*}}in function all {{.*}}clearing the call-used registers reached 'MM0, MM1, MM2, MM3, MM4, MM5, MM6, MM7', which this subtarget has no instruction to clear
; CHECK-NOT:  error:
; CHECK-NOT:  emitted
; CHECK:      end clearing sequence for function 'all'
; X87:        clearing sequence for function 'all':
; X87-NEXT:   return: clear-stack=emitted clear-registers=emitted clear-flags=emitted
; X87-NEXT:   return: clear-stack=emitted clear-registers=emitted clear-flags=emitted
define i64 @all(i64 %x, i1 %c) "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" {
  %s = alloca [4 x i64]
  call void @g(ptr %s)
  br i1 %c, label %a, label %b
a:
  ret i64 %x
b:
  ret i64 7
}

; General-purpose registers are always covered.
; CHECK:      clearing sequence for function 'all_gpr':
; CHECK-NEXT: return: clear-stack=emitted clear-registers=emitted clear-flags=emitted
define i64 @all_gpr(i64 %x) "zero-call-used-regs"="all-gpr" "zeroize-stack"="used" "zeroize-flags" {
  %s = alloca [4 x i64]
  call void @g(ptr %s)
  ret i64 %x
}

; The function writes no MMX register, so "used" selects none.
; CHECK:      clearing sequence for function 'used':
; CHECK-NEXT: return: clear-stack=emitted clear-registers=emitted clear-flags=emitted
define i64 @used(i64 %x) "zero-call-used-regs"="used" "zeroize-stack"="used" "zeroize-flags" {
  %s = alloca [4 x i64]
  call void @g(ptr %s)
  ret i64 %x
}

; A stack request alone needs only general-purpose scratch.
; CHECK:      clearing sequence for function 'stack_only':
; CHECK-NEXT: return: clear-stack=emitted clear-registers=emitted clear-flags=not-requested
; CHECK-NOT:  error:
define i64 @stack_only(i64 %x) "zeroize-stack"="used" {
  %s = alloca [4 x i64]
  call void @g(ptr %s)
  ret i64 %x
}
