; A clear of 256 bytes or more uses REP STOSQ when RDI and RCX are dead at the
; exit. Shorter clears, and exits where those registers are live, keep the
; loop.

; RUN: llc -O2 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs \
; RUN:   %s -o - | FileCheck %s --check-prefixes=CHECK,DEFAULT
; RUN: llc -O2 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs \
; RUN:   -x86-zeroize-stack-string-store-threshold=264 %s -o - \
; RUN:   | FileCheck %s --check-prefixes=CHECK,RAISED
; RUN: llc -O2 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs \
; RUN:   -x86-zeroize-stack-string-store-threshold=0 %s -o - \
; RUN:   | FileCheck %s --check-prefix=ZERO
; RUN: llc -O2 -mtriple=x86_64-unknown-linux-gnu -mattr=+sahf -verify-machineinstrs \
; RUN:   -basic-block-sections=all -filetype=obj %s -o /dev/null

declare void @consume(ptr)
declare i32 @__gxx_personality_v0(...)
declare void @may_throw(i32)
declare i32 @source(i32, i32) nounwind
declare i32 @finish(ptr, i32, i32, i32) nounwind
declare void @destroyed() nounwind

; With a zero threshold, empty frames and small immediate clears still need
; no string-store setup or scratch registers.
define void @empty_frame() "zeroize-stack"="used" "zero-call-used-regs"="skip" {
; ZERO-LABEL: empty_frame:
; ZERO:       # %bb.0:
; ZERO-NEXT:  retq
  ret void
}

define void @small_frame(i64 %value) "zeroize-stack"="used" "zero-call-used-regs"="skip" {
; ZERO-LABEL: small_frame:
; ZERO:       # %bb.0:
; ZERO-NEXT:  movq %rdi, -8(%rsp)
; ZERO-NEXT:  movq $0, -8(%rsp)
; ZERO-NEXT:  retq
  %slot = alloca i64, align 8
  store volatile i64 %value, ptr %slot
  ret void
}

; At threshold zero, the nonempty 240-byte loop range uses the string store.
; 240 bytes below the saved register: the loop, with its two temporaries
; cleared afterwards.
define i64 @below_threshold(i64 %x) "zeroize-stack"="used" "zero-call-used-regs"="skip" {
; CHECK-LABEL: below_threshold:
; ZERO-LABEL: below_threshold:
; CHECK:      callq consume
; ZERO:       movq $30, %rcx
; ZERO:       rep;stosq %rax, %es:(%rdi)
; CHECK:      leaq (%rsp), %r11
; CHECK-NEXT: movq $240, %r10
; CHECK:      [[LOOP:\.LBB[0-9_]+]]:
; CHECK:      movq $0, (%r11)
; CHECK-NEXT: addq $8, %r11
; CHECK-NEXT: subq $8, %r10
; CHECK-NEXT: jne [[LOOP]]
; CHECK-NOT:  stos
; CHECK:      retq
  %p = alloca [240 x i8], align 8
  call void @consume(ptr %p)
  ret i64 %x
}

; 256 bytes below the saved register. RAX holds the result, so it is kept in a
; free register across the store. The saved register's slot is restored and
; erased after the store, and the pointer, the count and the copy are cleared.
define i64 @at_threshold(i64 %x) "zeroize-stack"="used" "zero-call-used-regs"="skip" {
; CHECK-LABEL: at_threshold:
; CHECK:        callq consume
; DEFAULT:      leaq (%rsp), %rdi
; DEFAULT-NEXT: movq $32, %rcx
; DEFAULT-NEXT: movq %rax, %r11
; DEFAULT-NEXT: movq $0, %rax
; DEFAULT-NEXT: rep;stosq %rax, %es:(%rdi)
; DEFAULT-NEXT: movq %r11, %rax
; DEFAULT-NEXT: movq 256(%rsp), %rbx
; DEFAULT-NEXT: .cfi_restore %rbx
; DEFAULT-NEXT: movq $0, 256(%rsp)
; DEFAULT-NEXT: addq $264, %rsp
; DEFAULT-NEXT: .cfi_def_cfa %rsp, 8
; DEFAULT-NEXT: xorl %ecx, %ecx
; DEFAULT-NEXT: xorl %edi, %edi
; DEFAULT-NEXT: xorl %r11d, %r11d
; DEFAULT-NEXT: retq
; RAISED:       leaq (%rsp), %r11
; RAISED-NEXT:  movq $256, %r10
; RAISED:       jne
; RAISED-NOT:   stos
; RAISED:       retq
  %p = alloca [248 x i8], align 8
  call void @consume(ptr %p)
  ret i64 %x
}

; With no result RAX is dead. It is zeroed for the store and needs no copy.
define void @no_result() "zeroize-stack"="used" "zero-call-used-regs"="skip" {
; CHECK-LABEL: no_result:
; CHECK:      callq consume
; CHECK-NEXT: leaq (%rsp), %rdi
; CHECK-NEXT: movq $513, %rcx
; CHECK-NEXT: movq $0, %rax
; CHECK-NEXT: rep;stosq %rax, %es:(%rdi)
; CHECK-NEXT: addq $4104, %rsp
; CHECK-NEXT: .cfi_def_cfa %rsp, 8
; CHECK-NEXT: xorl %ecx, %ecx
; CHECK-NEXT: xorl %edi, %edi
; CHECK-NEXT: retq
  %p = alloca [4096 x i8], align 16
  call void @consume(ptr %p)
  ret void
}

; The ordinary return uses the string store. The save slots stay intact
; through it and are restored and erased afterwards. At the resume call RDI
; carries the exception pointer, so that exit keeps the loop.
define i32 @cleanup(i32 %value) uwtable "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" personality ptr @__gxx_personality_v0 {
; CHECK-LABEL: cleanup:
; CHECK:      callq finish
; CHECK:      leaq (%rsp), %rdi
; CHECK-NEXT: movq $65, %rcx
; CHECK-NEXT: movq %rax, %r11
; CHECK-NEXT: movq $0, %rax
; CHECK-NEXT: rep;stosq %rax, %es:(%rdi)
; CHECK-NEXT: movq %r11, %rax
; CHECK-NEXT: movq 520(%rsp), %rbx
; CHECK-NEXT: .cfi_restore %rbx
; CHECK-NEXT: movq 528(%rsp), %r14
; CHECK-NEXT: .cfi_restore %r14
; CHECK-NEXT: movq 536(%rsp), %r15
; CHECK-NEXT: .cfi_restore %r15
; CHECK-NEXT: movq 544(%rsp), %rbp
; CHECK-NEXT: .cfi_restore %rbp
; CHECK-NEXT: movq $0, 520(%rsp)
; CHECK-NEXT: movq $0, 528(%rsp)
; CHECK-NEXT: movq $0, 536(%rsp)
; CHECK-NEXT: movq $0, 544(%rsp)
; CHECK-NEXT: leaq 552(%rsp), %rsp
; CHECK-NEXT: .cfi_def_cfa %rsp, 8
; CHECK:      xorl %ecx, %ecx
; CHECK-NEXT: xorl %edi, %edi
; CHECK:      xorl %r11d, %r11d
; CHECK:      sahf
; CHECK:      retq
; CHECK:      movq %rbx, %rdi
; CHECK-NEXT: leaq (%rsp), %r11
; CHECK-NEXT: movq $520, %r10
; CHECK:      [[RESUMELOOP:\.LBB[0-9_]+]]:
; CHECK:      movq $0, (%r11)
; CHECK-NEXT: addq $8, %r11
; CHECK-NEXT: subq $8, %r10
; CHECK-NEXT: jne [[RESUMELOOP]]
; CHECK-NOT:  stos
; CHECK:      callq _Unwind_Resume
entry:
  %array = alloca [128 x i32], align 16
  call void @consume(ptr %array)
  %a = call i32 @source(i32 %value, i32 1)
  %b = call i32 @source(i32 %value, i32 2)
  %c = call i32 @source(i32 %value, i32 3)
  invoke void @may_throw(i32 %value) to label %normal unwind label %lpad
normal:
  %result = call i32 @finish(ptr %array, i32 %a, i32 %b, i32 %c)
  call void @destroyed()
  ret i32 %result
lpad:
  %exception = landingpad {ptr, i32} cleanup
  call void @destroyed()
  resume {ptr, i32} %exception
}
