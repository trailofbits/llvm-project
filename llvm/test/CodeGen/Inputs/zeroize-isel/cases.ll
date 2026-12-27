; Both selectors must wipe the same frame and scratch registers. The incoming
; value is also the result, so the epilogue must leave the result intact.
; CHECK-LABEL: probe:
; X86: movl %edi, %eax
; X86: movl $0, -4(%rsp)
; X86-NOT: %eax
; X86: xorl %r11d, %r11d
; X86: xchgq %r11, %rax
; X86: sahf
; X86-NEXT: xchgq %r11, %rax
; X86-NEXT: retq
; A64: str w0,
; A64: stp xzr, xzr, [x9]
; A64: mov sp, x9
; A64: mov x1, #0
; A64: mov x9, #0
; A64: mov x18, #0
; A64-NEXT: msr NZCV, xzr
; A64-NEXT: ret
; ARM: str r0,
; ARM: mov{{s?}} r2, #0
; ARM-NEXT: str r2, [r1]
; ARM: mov sp, r1
; ARM-DAG: mov{{s?}} r1, #0
; ARM-DAG: mov{{s?}} r2, #0
; ARM-DAG: mov{{s?}} r3, #0
; ARM-DAG: mov{{([.]w)?}} r12, #0
; ARM: uadd8 r1, r1, r1
; ARM-NEXT: msr APSR_nzcvq, r1
; ARM-NEXT: bx lr
define i32 @probe(i32 %x) #0 {
  %p = alloca i32, align 4
  store volatile i32 %x, ptr %p
  ret i32 %x
}

; CHECK-LABEL: large:
; X86: movq $64, %rcx
; X86: movq $0, %rax
; X86: rep;stosq
; X86: xorl %ecx, %ecx
; X86: xorl %edi, %edi
; A64: stp xzr, xzr, [x9]
; A64-NEXT: add x9, x9, #16
; A64-NEXT: cmp x9, x10
; A64-NEXT: b.ne
; A64: mov x9, #0
; A64-NEXT: mov x10, #0
; ARM: mov{{s?}} r1, #0
; ARM: str r1, [r0]
; ARM: cmp r0, r12
; ARM-NEXT: bne
; ARM: mov{{s?}} r0, #0
; ARM: mov{{([.]w)?}} r12, #0
define void @large() #1 {
  %p = alloca [512 x i8], align 4
  store volatile i32 1, ptr %p
  ret void
}

declare i32 @callee(i32) nounwind

; CHECK-LABEL: optional:
; X86: callq callee
; X86: sahf
; X86: retq
; A64: bl callee
; A64: msr NZCV, xzr
; A64: ret
; ARM: bl callee
; ARM: msr APSR_nzcvq,
; ARM: {{pop.*pc|bx[[:space:]]+lr|ldr.*pc}}
define i32 @optional(i32 %x) #2 {
  %r = tail call i32 @callee(i32 %x)
  ret i32 %r
}

; CHECK-LABEL: standalone:
; X86: xorl %eax, %eax
; X86: xorl %r11d, %r11d
; A64: mov x0, #0
; A64: mov x18, #0
; ARM: mov{{s?}} r0, #0
; ARM: mov{{([.]w)?}} r12, #0
; CHECK-NOT: {{sahf|msr}}
; CHECK: {{ret|bx[[:space:]]+lr}}
define void @standalone() #3 {
  ret void
}

; CHECK-LABEL: plain:
; CHECK-NOT: {{xor|mov|msr|sahf|str|stp}}
; CHECK: {{ret|bx[[:space:]]+lr}}
define void @plain() #4 {
  ret void
}

; A zero-extended byte already occupies the ABI result register on Arm.
; CHECK-LABEL: scalar:
; A64-NOT: mov x0, #0
; ARM-NOT: mov{{s?}} r0, #0
; X86: mov{{[bl]}} %{{dil|edi}}, %{{al|eax}}
; X86: sahf
; X86: retq
; A64: mov x1, #0
; A64-NOT: mov x0, #0
; A64: msr NZCV, xzr
; ARM: mov{{s?}} r1, #0
; ARM-NOT: mov{{s?}} r0, #0
; ARM: msr APSR_nzcvq,
define zeroext i8 @scalar(i8 zeroext %x) #2 {
  ret i8 %x
}

; The narrower policy clears the two consumed arguments only.
; CHECK-LABEL: used:
; X86: movl %esi, (%rdi)
; X86-DAG: xorl %edi, %edi
; X86-DAG: xorl %esi, %esi
; X86-NEXT: retq
; A64: str w1, [x0]
; A64-DAG: mov x0, #0
; A64-DAG: mov x1, #0
; A64-NEXT: ret
; ARM: str r1, [r0]
; ARM-DAG: mov{{s?}} r0, #0
; ARM-DAG: mov{{s?}} r1, #0
; ARM-NEXT: bx lr
define void @used(ptr %dst, i32 %x) #5 {
  store volatile i32 %x, ptr %dst
  ret void
}

attributes #0 = { "zeroize-stack"="used" "zero-call-used-regs"="all-gpr" "zeroize-flags" }
attributes #1 = { "zeroize-stack"="used" "zero-call-used-regs"="all-gpr" }
attributes #2 = { "zero-call-used-regs"="all-gpr" "zeroize-flags" }
attributes #3 = { "zero-call-used-regs"="all-gpr" }
attributes #4 = { nounwind }
attributes #5 = { "zero-call-used-regs"="used-gpr" }
