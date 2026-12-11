// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
.text
.globl __wrap__Unwind_Resume
.type __wrap__Unwind_Resume,@function
__wrap__Unwind_Resume:
  .cfi_startproc
  // The retained frame is above this call's return address. Copy its bytes
  // without C++ loads from an object whose lifetime has ended.
  movq ces_unwind_buffer(%rip), %rax
  leaq ces_unwind_sample(%rip), %rdx
.irp Offset,0,8,16,24,32,40,48,56
  movq \Offset(%rax), %rcx
  movq %rcx, \Offset(%rdx)
.endr
  incl ces_unwind_visits(%rip)
  // Keep RDI (the exception object) and the original return address.
  jmp __real__Unwind_Resume
  .cfi_endproc
.size __wrap__Unwind_Resume, .-__wrap__Unwind_Resume
.section .note.GNU-stack,"",@progbits
