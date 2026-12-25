; RUN: llc -mtriple=x86_64-linux-gnu -verify-machineinstrs %S/../Inputs/zeroize-scalar-return.ll -o - | FileCheck %s --check-prefixes=CHECK,SSE,INT
; RUN: llc -mtriple=x86_64-linux-gnu -mattr=+avx -verify-machineinstrs %S/../Inputs/zeroize-scalar-return.ll -o - | FileCheck %s --check-prefixes=CHECK,AVX,INT
; RUN: llc -mtriple=x86_64-linux-gnu -O0 -verify-machineinstrs -filetype=obj %S/../Inputs/zeroize-scalar-return.ll -o /dev/null

; X86 GlobalISel cannot yet select the vector extracts. Require it to
; handle the integer reproducers without falling back to SelectionDAG.
; RUN: llvm-extract --func=low32 --func=low16 --func=low8 %S/../Inputs/zeroize-scalar-return.ll -o %t.bc
; RUN: llc -mtriple=x86_64-linux-gnu -global-isel=1 -global-isel-abort=1 -verify-machineinstrs %t.bc -o - | FileCheck %s --check-prefix=INT
;
; A scalar clear must retain the low bits even for a forwarded value.
; CHECK-LABEL: first:
; SSE: movq %xmm0, %xmm0
; AVX: vmovq %xmm0, %xmm0
; CHECK-NOT: %xmm0
; CHECK: retq
; CHECK-LABEL: single:
; SSE: pslldq $12, %xmm0
; SSE-NEXT: psrldq $12, %xmm0
; AVX: vpslldq $12, %xmm0, %xmm0
; AVX-NEXT: vpsrldq $12, %xmm0, %xmm0
; CHECK-NOT: %xmm0
; CHECK: retq
; INT-LABEL: low32:
; INT: movl %eax, %eax
; INT-LABEL: low16:
; INT: movzwl %ax, %eax
; INT-LABEL: low8:
; INT: movzbl %al, %eax
; INT-NOT: movzbl
; CHECK-LABEL: low1:
; CHECK: andl $1, %eax
; CHECK-LABEL: low17:
; CHECK: andl $131071, %eax
; CHECK-LABEL: low48:
; CHECK: shlq $16, %rax
; CHECK-NEXT: shrq $16, %rax
; CHECK-LABEL: signed16:
; CHECK: {{cwtl|movswl %ax, %eax}}
; CHECK-NOT: movzwl
; CHECK-LABEL: unsigned8:
; CHECK: movzbl %al, %eax
; CHECK-LABEL: undefined:
; CHECK-NOT: pslldq
; CHECK: retq
; CHECK-LABEL: full:
; CHECK-NOT: %eax
; CHECK: retq
; CHECK-LABEL: registers_only:
; CHECK-NOT: %xmm0
; CHECK: retq
