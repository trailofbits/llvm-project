; A split-stack request the target cannot honor is a usage error, not a
; compiler crash.

; RUN: split-file %s %t
; RUN: not llc -mtriple=x86_64-unknown-none-elf -filetype=null %t/plain.ll 2>&1 | FileCheck %s --check-prefix=PLATFORM
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -filetype=null %t/vararg.ll 2>&1 | FileCheck %s --check-prefix=VARARG
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -filetype=null %t/nest.ll 2>&1 | FileCheck %s --check-prefix=NEST
; The platform is reported even when the scratch register holds an argument.
; RUN: not llc -mtriple=i386-unknown-none-elf -filetype=null %t/inreg3.ll 2>&1 | FileCheck %s --check-prefix=PLATFORM
; RUN: not llc -mtriple=i386-unknown-freebsd -filetype=null %t/inreg3.ll 2>&1 | FileCheck %s --check-prefix=FREEBSD
; A frame of 256 bytes or more computes the address to compare in the scratch
; register. A smaller frame compares the stack pointer and leaves the argument
; alone, except on 32-bit Darwin, which loads the TLS offset into the register.
; RUN: llc -mtriple=i386-unknown-linux-gnu %t/inreg3.ll -o - | FileCheck %s --check-prefix=SMALL
; RUN: not llc -mtriple=i386-unknown-linux-gnu -filetype=null %t/inreg3-large.ll 2>&1 | FileCheck %s --check-prefix=SCRATCH
; RUN: not llc -mtriple=i386-apple-darwin -filetype=null %t/inreg3.ll 2>&1 | FileCheck %s --check-prefix=SCRATCH
; RUN: llc -mtriple=i386-unknown-linux-gnu -filetype=null %t/inreg2.ll
; RUN: llc -mtriple=i386-unknown-linux-gnu -filetype=null %t/inreg2-large.ll
; On x86-64 the call to __morestack passes its operands in R10 and R11 at any
; frame size, and keeps a nest argument in RAX. An argument in one of them, or
; in a part of one, is rejected. An argument that is not used is not live.
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -filetype=null %t/r11.ll 2>&1 | FileCheck %s --check-prefix=SCRATCH
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -filetype=null %t/r11d.ll 2>&1 | FileCheck %s --check-prefix=SCRATCH
; RUN: not llc -mtriple=x86_64-pc-windows-msvc -filetype=null %t/r10.ll 2>&1 | FileCheck %s --check-prefix=SCRATCH
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -filetype=null %t/nest-rax.ll 2>&1 | FileCheck %s --check-prefix=SCRATCH
; RUN: llc -mtriple=x86_64-unknown-linux-gnu %t/r11-unused.ll -o - | FileCheck %s --check-prefix=UNUSED
; GlobalISel records an argument as live-in whether or not it is read.
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -global-isel %t/r11-unused.ll -o - | FileCheck %s --check-prefix=UNUSED
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -global-isel %t/r11d-unused.ll -o - | FileCheck %s --check-prefix=UNUSED
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -global-isel -filetype=null %t/r11.ll 2>&1 | FileCheck %s --check-prefix=SCRATCH
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -global-isel -filetype=null %t/r11d.ll 2>&1 | FileCheck %s --check-prefix=SCRATCH
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -O0 -filetype=null %t/r11.ll 2>&1 | FileCheck %s --check-prefix=SCRATCH
; RUN: llc -mtriple=x86_64-unknown-linux-gnu %t/rax.ll -o - | FileCheck %s --check-prefix=RAX
; An argument kept live-in by a dead PHI is not read when the register is
; rewritten first, even by a write to R11D alone. It is read when a later block
; uses it. Without -disable-cgp and -disable-lsr the PHI is removed earlier.
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -disable-cgp -disable-lsr %t/stale-redefined.ll -o - | FileCheck %s --check-prefix=REDEF
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -disable-cgp -disable-lsr -filetype=null %t/stale-read.ll 2>&1 | FileCheck %s --check-prefix=SCRATCH
; A function that needs no stack check keeps its argument in the register.
; RUN: llc -mtriple=i386-unknown-linux-gnu %t/leaf.ll -o - | FileCheck %s --check-prefix=LEAF
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -filetype=null %t/plain.ll

; PLATFORM: LLVM ERROR: Segmented stacks not supported on this platform.
; PLATFORM-NOT: PLEASE submit a bug report
; FREEBSD: LLVM ERROR: Segmented stacks not supported on FreeBSD i386.
; FREEBSD-NOT: PLEASE submit a bug report
; VARARG: LLVM ERROR: Segmented stacks do not support vararg functions.
; VARARG-NOT: PLEASE submit a bug report
; NEST: LLVM ERROR: Cannot use segmented stacks with functions that have nested arguments.
; NEST-NOT: PLEASE submit a bug report
; SCRATCH: LLVM ERROR: Segmented stacks do not support an argument in the scratch register.
; SCRATCH-NOT: PLEASE submit a bug report
; SMALL-LABEL: f:
; SMALL:      cmpl %gs:48, %esp
; SMALL-NEXT: jbe
; SMALL-NOT:  %ecx
; SMALL:      movl %ecx, %esi
; SMALL:      calll use
; SMALL:      movl %esi, %eax
; SMALL:      pushl $0
; SMALL-NEXT: pushl $44
; SMALL-NEXT: calll __morestack
; UNUSED-LABEL: f:
; UNUSED:      cmpq %fs:112, %rsp
; UNUSED-NOT:  %r11
; UNUSED:      movl $0, %r11d
; UNUSED-NEXT: callq __morestack
; RAX-LABEL: f:
; RAX:      cmpq %fs:112, %rsp
; RAX-NEXT: jbe
; RAX-NOT:  %rax
; RAX:      movq %rax, %rbx
; RAX:      callq use
; RAX:      movq %rbx, %rax
; RAX:      movl $40, %r10d
; RAX-NEXT: movl $0, %r11d
; RAX-NEXT: callq __morestack
; REDEF-LABEL: f:
; REDEF:      cmpq %fs:112, %rsp
; REDEF-NEXT: jbe
; REDEF-NOT:  %r11
; REDEF:      movl $7, %r11d
; REDEF:      movl $0, %r11d
; REDEF-NEXT: callq __morestack
; LEAF-LABEL: leaf:
; LEAF-NOT: __morestack
; LEAF: movl %ecx, %eax
; LEAF-NEXT: retl

;--- plain.ll
declare void @use(ptr)

define i32 @f(i32 %a) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  ret i32 %a
}

;--- vararg.ll
declare void @use(ptr)

define i32 @f(i32 %a, ...) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  ret i32 %a
}

;--- nest.ll
declare void @use(ptr)

define i32 @f(ptr nest %c, i32 %n) "split-stack" {
  %buf = alloca i8, i32 %n
  call void @use(ptr %buf)
  ret i32 %n
}

;--- inreg3.ll
declare void @use(ptr, i32, i32, i32)

define i32 @f(i32 inreg %a, i32 inreg %b, i32 inreg %c) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf, i32 %a, i32 %b, i32 %c)
  ret i32 %c
}

;--- inreg3-large.ll
declare void @use(ptr, i32, i32, i32)

define i32 @f(i32 inreg %a, i32 inreg %b, i32 inreg %c) "split-stack" {
  %buf = alloca [400 x i8]
  call void @use(ptr %buf, i32 %a, i32 %b, i32 %c)
  ret i32 %c
}

;--- inreg2.ll
declare void @use(ptr, i32, i32, i32)

define i32 @f(i32 inreg %a, i32 inreg %b, i32 %c) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf, i32 %a, i32 %b, i32 %c)
  ret i32 %c
}

;--- inreg2-large.ll
declare void @use(ptr, i32, i32, i32)

define i32 @f(i32 inreg %a, i32 inreg %b, i32 %c) "split-stack" {
  %buf = alloca [400 x i8]
  call void @use(ptr %buf, i32 %a, i32 %b, i32 %c)
  ret i32 %c
}

;--- r11.ll
declare void @use(ptr)

define preserve_nonecc i64 @f(i64 %a1, i64 %a2, i64 %a3, i64 %a4, i64 %a5, i64 %a6, i64 %a7, i64 %a8, i64 %a9, i64 %a10, i64 %a11) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  ret i64 %a11
}

;--- r11d.ll
declare void @use(ptr)

define preserve_nonecc i32 @f(i32 %a1, i32 %a2, i32 %a3, i32 %a4, i32 %a5, i32 %a6, i32 %a7, i32 %a8, i32 %a9, i32 %a10, i32 %a11) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  ret i32 %a11
}

;--- r11-unused.ll
declare void @use(ptr)

define preserve_nonecc i64 @f(i64 %a1, i64 %a2, i64 %a3, i64 %a4, i64 %a5, i64 %a6, i64 %a7, i64 %a8, i64 %a9, i64 %a10, i64 %a11) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  ret i64 %a1
}

;--- r11d-unused.ll
declare void @use(ptr)

define preserve_nonecc i32 @f(i32 %a1, i32 %a2, i32 %a3, i32 %a4, i32 %a5, i32 %a6, i32 %a7, i32 %a8, i32 %a9, i32 %a10, i32 %a11) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  ret i32 %a1
}

;--- rax.ll
declare void @use(ptr)

define preserve_nonecc i64 @f(i64 %a1, i64 %a2, i64 %a3, i64 %a4, i64 %a5, i64 %a6, i64 %a7, i64 %a8, i64 %a9, i64 %a10, i64 %a11, i64 %a12) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  ret i64 %a12
}

;--- r10.ll
declare void @use(ptr)

define x86_regcallcc i64 @f(i64 %a1, i64 %a2, i64 %a3, i64 %a4, i64 %a5, i64 %a6, i64 %a7, i64 %a8) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  ret i64 %a8
}

;--- nest-rax.ll
declare void @use(ptr)

define x86_regcallcc i64 @f(ptr nest %c, i64 %a1) "split-stack" {
  %buf = alloca [32 x i8]
  call void @use(ptr %buf)
  call void @use(ptr %c)
  ret i64 %a1
}

;--- stale-redefined.ll
declare void @use(ptr)
declare void @sink(i32)
define preserve_nonecc i32 @f(i32 %a1, i32 %a2, i32 %a3, i32 %a4, i32 %a5, i32 %a6, i32 %a7, i32 %a8, i32 %a9, i32 %a10, i32 %a11) "split-stack" {
entry:
  %buf = alloca [32 x i8]
  %v = call i32 asm "movl $$7, $0", "={r11}"()
  %w = add i32 %v, %a1
  call void @use(ptr %buf)
  call void @sink(i32 %w)
  br label %loop
loop:
  %p = phi i32 [ %a11, %entry ], [ %p, %loop ]
  %i = phi i32 [ 0, %entry ], [ %n, %loop ]
  %n = add i32 %i, 1
  %c = icmp eq i32 %n, %a1
  br i1 %c, label %out, label %loop
out:
  ret i32 %a1
}

;--- stale-read.ll
declare void @use(ptr)
declare void @sink(i32)
define preserve_nonecc i32 @f(i32 %a1, i32 %a2, i32 %a3, i32 %a4, i32 %a5, i32 %a6, i32 %a7, i32 %a8, i32 %a9, i32 %a10, i32 %a11) "split-stack" {
entry:
  %buf = alloca [32 x i8]
  call void asm sideeffect "nop", ""()
  br label %loop
loop:
  %p = phi i32 [ %a11, %entry ], [ %p, %loop ]
  %i = phi i32 [ 0, %entry ], [ %n, %loop ]
  %n = add i32 %i, 1
  %c = icmp eq i32 %n, %a1
  br i1 %c, label %out, label %loop
out:
  ret i32 %a11
}

;--- leaf.ll
define i32 @leaf(i32 inreg %a, i32 inreg %b, i32 inreg %c) "split-stack" {
  ret i32 %c
}
