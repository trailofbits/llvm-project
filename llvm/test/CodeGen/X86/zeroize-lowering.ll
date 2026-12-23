; What the X86 lowering of llvm.zeroize accepts and what it refuses.
;
; The intrinsic promises a sequence, not just the bytes: no external call and no
; call frame. Where that sequence cannot be formed there is nothing weaker to
; fall back on, so the answer is an error rather than a different clear. Each
; refusal below is a case where no encoding of the sequence exists, and each is
; checked on both selectors so that neither quietly does something else.
;
; The cases that do lower and the cases that are refused cannot share a run,
; because the error stops compilation, hence split-file.

; RUN: split-file %s %t

;; The sequence addresses and counts in registers as wide as a pointer: %rdi and
;; %rcx under LP64, %edi and %ecx on 32-bit x86 and on x32. x32 has the wider
;; registers, but the string instruction that reads a 32-bit pointer as it
;; stands is the one that counts in %ecx. A refusal that turns on a width is
;; therefore checked once for each width.
;;
;; -O0 is added where the operand is one the type legalizer would have to
;; expand on a 32-bit subtarget. It has no rule for an intrinsic node and dies
;; before any lowering hook runs, so the refusal has to come before it there
;; too.

;; A string instruction writes ES:[RDI] and cannot override its destination
;; segment (Intel SDM, STOS: "The ES segment cannot be overridden with a
;; segment override prefix"), so no encoding reaches a GS, FS or SS region.
;; Clearing the flat address the offset names would erase unrelated memory and
;; leave the region intact, silently.
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu < %t/segment.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=SEGMENT
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -global-isel \
; RUN:   -global-isel-abort=1 < %t/segment.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=SEGMENT
; RUN: not llc -mtriple=i386-unknown-linux-gnu < %t/segment.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=SEGMENT
; RUN: not llc -mtriple=i386-unknown-linux-gnu -global-isel \
; RUN:   -global-isel-abort=1 < %t/segment.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=SEGMENT
; RUN: not llc -mtriple=x86_64-unknown-linux-gnux32 < %t/segment.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=SEGMENT
; RUN: not llc -mtriple=x86_64-unknown-linux-gnux32 -global-isel \
; RUN:   -global-isel-abort=1 < %t/segment.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=SEGMENT

;; A PTR32 pointer is 32 bits wide and is not an address until widened.
;; GlobalISel models p0 only and cannot widen one, so both selectors refuse
;; rather than one supporting the space and the other falling back.
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu < %t/ptr32.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=PTR32
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -global-isel \
; RUN:   -global-isel-abort=1 < %t/ptr32.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=PTR32

;; Where the registers are 32 bits wide it is the PTR64 pointer that is not an
;; address as it stands. On 32-bit x86 it has no legal type either.
; RUN: not llc -mtriple=i386-unknown-linux-gnu < %t/ptr64.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=PTR64
; RUN: not llc -mtriple=i386-unknown-linux-gnu -O0 < %t/ptr64.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=PTR64
; RUN: not llc -mtriple=i386-unknown-linux-gnu -global-isel \
; RUN:   -global-isel-abort=1 < %t/ptr64.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=PTR64
; RUN: not llc -mtriple=x86_64-unknown-linux-gnux32 < %t/ptr64.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=PTR64
; RUN: not llc -mtriple=x86_64-unknown-linux-gnux32 -global-isel \
; RUN:   -global-isel-abort=1 < %t/ptr64.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=PTR64

;; A count that cannot be shown to fit in %rcx is refused rather than
;; truncated: a wipe that quietly clears fewer bytes than asked is worse than
;; one that refuses.
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu < %t/count.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=COUNT
; RUN: not llc -mtriple=x86_64-unknown-linux-gnu -global-isel \
; RUN:   -global-isel-abort=1 < %t/count.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=COUNT

;; The same for %ecx, which makes the usual i64 count one that has to be shown
;; to fit. x32 could hold it in %rcx, but its sequence does not count there.
; RUN: not llc -mtriple=i386-unknown-linux-gnu < %t/count32.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=COUNT32
; RUN: not llc -mtriple=i386-unknown-linux-gnu -O0 < %t/count32.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=COUNT32
; RUN: not llc -mtriple=i386-unknown-linux-gnu -global-isel \
; RUN:   -global-isel-abort=1 < %t/count32.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=COUNT32
; RUN: not llc -mtriple=x86_64-unknown-linux-gnux32 < %t/count32.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=COUNT32
; RUN: not llc -mtriple=x86_64-unknown-linux-gnux32 -global-isel \
; RUN:   -global-isel-abort=1 < %t/count32.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=COUNT32

;; -ffixed-edi takes EDI away from the allocator and from the registers the
;; prologue saves, on 32-bit x86 only. The sequence has no other register to
;; address through, so it would overwrite what the user keeps there and nothing
;; would put it back. memset drops rep;stos for the same reason, but it has
;; other stores to use instead.
; RUN: not llc -mtriple=i386-unknown-linux-gnu < %t/reserved-edi.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=EDI
; RUN: not llc -mtriple=i386-unknown-linux-gnu -O0 < %t/reserved-edi.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=EDI
; RUN: not llc -mtriple=i386-unknown-linux-gnu -global-isel \
; RUN:   -global-isel-abort=1 < %t/reserved-edi.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=EDI
; RUN: not llc -mtriple=i386-unknown-linux-code16 < %t/reserved-edi.ll 2>&1 \
; RUN:   | FileCheck %s --check-prefix=EDI

;; In 64-bit mode the feature reserves nothing, so there is nothing to refuse
;; and the same function lowers.
; RUN: llc -mtriple=x86_64-unknown-linux-gnux32 -verify-machineinstrs \
; RUN:   < %t/reserved-edi.ll | FileCheck %s --check-prefix=EDI-FREE32
; RUN: llc -mtriple=x86_64-unknown-linux-gnux32 -global-isel \
; RUN:   -global-isel-abort=1 -verify-machineinstrs < %t/reserved-edi.ll \
; RUN:   | FileCheck %s --check-prefix=EDI-FREE32
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs \
; RUN:   < %t/reserved-edi.ll | FileCheck %s --check-prefix=EDI-FREE64
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -global-isel -global-isel-abort=1 \
; RUN:   -verify-machineinstrs < %t/reserved-edi.ll \
; RUN:   | FileCheck %s --check-prefix=EDI-FREE64

;; Everything that does lower, on both selectors and at both -O0 and -O2.
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs \
; RUN:   < %t/lower.ll | FileCheck %s --check-prefix=LOWER
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -global-isel -global-isel-abort=1 \
; RUN:   -verify-machineinstrs < %t/lower.ll | FileCheck %s --check-prefix=LOWER
; RUN: llc -O0 -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs \
; RUN:   < %t/lower.ll | FileCheck %s --check-prefix=LOWER
; RUN: llc -O0 -mtriple=x86_64-unknown-linux-gnu -global-isel \
; RUN:   -global-isel-abort=1 -verify-machineinstrs < %t/lower.ll \
; RUN:   | FileCheck %s --check-prefix=LOWER

;; The same where the registers are 32 bits wide, and once more for the Windows
;; ABI, whose pointers the 270 to 272 address spaces are.
; RUN: llc -mtriple=i386-unknown-linux-gnu -verify-machineinstrs \
; RUN:   < %t/lower32.ll | FileCheck %s --check-prefix=LOWER32
; RUN: llc -mtriple=i386-unknown-linux-gnu -global-isel -global-isel-abort=1 \
; RUN:   -verify-machineinstrs < %t/lower32.ll \
; RUN:   | FileCheck %s --check-prefix=LOWER32
; RUN: llc -O0 -mtriple=i386-unknown-linux-gnu -verify-machineinstrs \
; RUN:   < %t/lower32.ll | FileCheck %s --check-prefix=LOWER32
; RUN: llc -O0 -mtriple=i386-unknown-linux-gnu -global-isel \
; RUN:   -global-isel-abort=1 -verify-machineinstrs < %t/lower32.ll \
; RUN:   | FileCheck %s --check-prefix=LOWER32
; RUN: llc -mtriple=x86_64-unknown-linux-gnux32 -verify-machineinstrs \
; RUN:   < %t/lower32.ll | FileCheck %s --check-prefix=LOWER32
; RUN: llc -mtriple=x86_64-unknown-linux-gnux32 -global-isel \
; RUN:   -global-isel-abort=1 -verify-machineinstrs < %t/lower32.ll \
; RUN:   | FileCheck %s --check-prefix=LOWER32
; RUN: llc -O0 -mtriple=x86_64-unknown-linux-gnux32 -verify-machineinstrs \
; RUN:   < %t/lower32.ll | FileCheck %s --check-prefix=LOWER32
; RUN: llc -O0 -mtriple=x86_64-unknown-linux-gnux32 -global-isel \
; RUN:   -global-isel-abort=1 -verify-machineinstrs < %t/lower32.ll \
; RUN:   | FileCheck %s --check-prefix=LOWER32
; RUN: llc -mtriple=i686-pc-windows-msvc -verify-machineinstrs \
; RUN:   < %t/lower32.ll | FileCheck %s --check-prefix=LOWER32

;; MachineOutliner takes the no-call-frame half away without removing anything:
;; it lifts a repeated run into a function and leaves a call behind. The clear
;; stays an opaque pseudo until emission, past the outliner, and
;; X86InstrInfo::getOutliningTypeImpl refuses it.
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -enable-machine-outliner \
; RUN:   -verify-machineinstrs < %t/outliner.ll \
; RUN:   | FileCheck %s --check-prefix=OUTLINE

;; The outliner runs wherever it is asked to, so the 32-bit pseudo is refused
;; as well.
; RUN: llc -mtriple=x86_64-unknown-linux-gnux32 -enable-machine-outliner \
; RUN:   -verify-machineinstrs < %t/outliner32.ll \
; RUN:   | FileCheck %s --check-prefix=OUTLINE32
; RUN: llc -mtriple=i386-unknown-linux-gnu -enable-machine-outliner \
; RUN:   -verify-machineinstrs < %t/outliner32.ll \
; RUN:   | FileCheck %s --check-prefix=OUTLINE32

;; What address space 256 is supposed to mean, as the reference for why the
;; clear cannot reach it. SelectionDAG only: GlobalISel cannot legalize a store
;; through a non-p0 pointer, which is unrelated to llvm.zeroize.
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs \
; RUN:   < %t/segment-reference.ll | FileCheck %s --check-prefix=SEGREF

; SEGMENT: error: {{.*}}in function zeroize_gs {{.*}}llvm.zeroize cannot clear a segment-relative region
; SEGMENT: error: {{.*}}in function zeroize_fs {{.*}}llvm.zeroize cannot clear a segment-relative region
; SEGMENT: error: {{.*}}in function zeroize_ss {{.*}}llvm.zeroize cannot clear a segment-relative region
; SEGMENT-NOT: PLEASE submit a bug report

; PTR32: error: {{.*}}llvm.zeroize cannot clear a region whose pointer is not a 64-bit address
; PTR32-NOT: PLEASE submit a bug report
; PTR32-NOT: Cannot emit physreg copy

; PTR64: error: {{.*}}llvm.zeroize cannot clear a region whose pointer is not a 32-bit address
; PTR64-NOT: PLEASE submit a bug report
; PTR64-NOT: Cannot emit physreg copy
; PTR64-NOT: Do not know how to expand

; COUNT: error: {{.*}}llvm.zeroize cannot clear a region whose length does not fit in 64 bits
; COUNT-NOT: PLEASE submit a bug report
; COUNT-NOT: Do not know how to expand

; COUNT32: error: {{.*}}in function constant_too_large {{.*}}llvm.zeroize cannot clear a region whose length does not fit in 32 bits
; COUNT32: error: {{.*}}in function unknown {{.*}}llvm.zeroize cannot clear a region whose length does not fit in 32 bits
; COUNT32: error: {{.*}}in function unknown_odd_width {{.*}}llvm.zeroize cannot clear a region whose length does not fit in 32 bits
; COUNT32-NOT: PLEASE submit a bug report
; COUNT32-NOT: Do not know how to expand

; EDI: error: {{.*}}llvm.zeroize cannot clear a region while EDI is reserved
; EDI-NOT: PLEASE submit a bug report

; EDI-FREE32-LABEL: reserved:
; EDI-FREE32:         rep;stosb %al, %es:(%edi)
; EDI-FREE64-LABEL: reserved:
; EDI-FREE64:         rep;stosb %al, %es:(%rdi)

;; Address spaces 0, 1 and 272 are flat 64-bit pointers and need no adjustment.
; LOWER-LABEL: flat:
; LOWER:         rep;stosb
; LOWER-LABEL: user_defined:
; LOWER:         rep;stosb
; LOWER-LABEL: ptr64:
; LOWER:         rep;stosb

;; A count wider than 64 bits whose value provably fits asks for nothing more,
;; so it is narrowed rather than refused. The narrowing happens before the type
;; legalizer, which has no rule for expanding a wide operand of an intrinsic.
; LOWER-LABEL: wide_count_that_fits:
; LOWER:         movl $32, %ecx
; LOWER:         rep;stosb

;; Address spaces 0, 1, 270 and 271 are flat 32-bit pointers here and need no
;; adjustment. That holds on x32 because the 32-bit string instruction reads no
;; more of the register than that.
; LOWER32-LABEL: flat:
; LOWER32:         rep;stosb %al, %es:(%edi)
; LOWER32-LABEL: user_defined:
; LOWER32:         rep;stosb %al, %es:(%edi)
; LOWER32-LABEL: ptr32_sptr:
; LOWER32:         rep;stosb %al, %es:(%edi)
; LOWER32-LABEL: ptr32_uptr:
; LOWER32:         rep;stosb %al, %es:(%edi)

;; A count wider than 32 bits whose value provably fits is narrowed, up to the
;; largest value that does. count32.ll has the next one up.
; LOWER32-LABEL: wide_count_that_fits:
; LOWER32:         movl $32, %ecx
; LOWER32:         rep;stosb %al, %es:(%edi)
; LOWER32-LABEL: widest_count_that_fits:
; LOWER32:         movl $-1, %ecx
; LOWER32:         rep;stosb %al, %es:(%edi)
; LOWER32-LABEL: wider_count_that_fits:
; LOWER32:         movl $48, %ecx
; LOWER32:         rep;stosb %al, %es:(%edi)

;; A count narrower than the pointer's index type is widened to it before
;; instruction selection, so one whose type has no register lowers as well.
; LOWER32-LABEL: one_bit_count:
; LOWER32:         movl $1, %ecx
; LOWER32:         rep;stosb %al, %es:(%edi)
; LOWER32-LABEL: odd_width_count:
; LOWER32:         rep;stosb %al, %es:(%edi)

;; An ordinary store to address space 256 carries the segment override, which is
;; what makes the pointer a GS offset and what the clearing sequence cannot do.
; SEGREF-LABEL: store_gs:
; SEGREF:         movq $0, %gs:(%rdi)

;; Each clear keeps its own rep;stosb and none becomes a call. The run is long
;; enough to be worth outlining and does not reach the return, so without the
;; refusal the clear would land in OUTLINED_FUNCTION_0 reached by callq. The
;; same shape with a memset is still outlined, so the difference is what is
;; pinned rather than the outliner being off.
; OUTLINE-LABEL: zeroize_a:
; OUTLINE-NOT:     callq OUTLINED_FUNCTION
; OUTLINE:         rep;stosb
; OUTLINE-NOT:     callq OUTLINED_FUNCTION
; OUTLINE:         retq
; OUTLINE-LABEL: zeroize_b:
; OUTLINE-NOT:     callq OUTLINED_FUNCTION
; OUTLINE:         rep;stosb
; OUTLINE-NOT:     callq OUTLINED_FUNCTION
; OUTLINE:         retq
; OUTLINE-LABEL: memset_a:
; OUTLINE:         callq OUTLINED_FUNCTION

; OUTLINE32-LABEL: zeroize_a:
; OUTLINE32-NOT:     call{{[lq]}} OUTLINED_FUNCTION
; OUTLINE32:         rep;stosb %al, %es:(%edi)
; OUTLINE32-NOT:     call{{[lq]}} OUTLINED_FUNCTION
; OUTLINE32:         ret{{[lq]}}
; OUTLINE32-LABEL: zeroize_b:
; OUTLINE32-NOT:     call{{[lq]}} OUTLINED_FUNCTION
; OUTLINE32:         rep;stosb %al, %es:(%edi)
; OUTLINE32-NOT:     call{{[lq]}} OUTLINED_FUNCTION
; OUTLINE32:         ret{{[lq]}}
; OUTLINE32-LABEL: memset_a:
; OUTLINE32:         call{{[lq]}} OUTLINED_FUNCTION

;--- segment.ll
declare void @llvm.zeroize.p256.i64(ptr addrspace(256), i64)
declare void @llvm.zeroize.p257.i64(ptr addrspace(257), i64)
declare void @llvm.zeroize.p258.i64(ptr addrspace(258), i64)

define void @zeroize_gs(ptr addrspace(256) %p) {
  call void @llvm.zeroize.p256.i64(ptr addrspace(256) %p, i64 16)
  ret void
}

define void @zeroize_fs(ptr addrspace(257) %p) {
  call void @llvm.zeroize.p257.i64(ptr addrspace(257) %p, i64 16)
  ret void
}

define void @zeroize_ss(ptr addrspace(258) %p) {
  call void @llvm.zeroize.p258.i64(ptr addrspace(258) %p, i64 16)
  ret void
}

;--- ptr32.ll
target datalayout = "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"

declare void @llvm.zeroize.p270.i64(ptr addrspace(270), i64)

define void @zeroize_sptr(ptr addrspace(270) %p) {
  call void @llvm.zeroize.p270.i64(ptr addrspace(270) %p, i64 16)
  ret void
}

;--- count.ll
declare void @llvm.zeroize.p0.i128(ptr, i128)

;; 2^64, one past what %rcx can hold.
define void @constant_too_large(ptr %p) {
  call void @llvm.zeroize.p0.i128(ptr %p, i128 18446744073709551616)
  ret void
}

;; Not known, so nothing can be shown about it.
define void @unknown(ptr %p, i128 %n) {
  call void @llvm.zeroize.p0.i128(ptr %p, i128 %n)
  ret void
}

;--- lower.ll
target datalayout = "e-m:e-p270:32:32-p271:32:32-p272:64:64-i64:64-i128:128-f80:128-n8:16:32:64-S128"

declare void @llvm.zeroize.p0.i64(ptr, i64)
declare void @llvm.zeroize.p1.i64(ptr addrspace(1), i64)
declare void @llvm.zeroize.p272.i64(ptr addrspace(272), i64)
declare void @llvm.zeroize.p0.i128(ptr, i128)

define void @flat(ptr %p) {
  call void @llvm.zeroize.p0.i64(ptr %p, i64 16)
  ret void
}

define void @user_defined(ptr addrspace(1) %p) {
  call void @llvm.zeroize.p1.i64(ptr addrspace(1) %p, i64 16)
  ret void
}

define void @ptr64(ptr addrspace(272) %p) {
  call void @llvm.zeroize.p272.i64(ptr addrspace(272) %p, i64 16)
  ret void
}

define void @wide_count_that_fits(ptr %p) {
  call void @llvm.zeroize.p0.i128(ptr %p, i128 32)
  ret void
}

;--- segment-reference.ll
define void @store_gs(ptr addrspace(256) %p) {
  store i64 0, ptr addrspace(256) %p
  ret void
}

;--- outliner.ll
declare void @llvm.zeroize.p0.i64(ptr nocapture writeonly, i64)
declare void @llvm.memset.p0.i64(ptr nocapture writeonly, i8, i64, i1)

define i64 @zeroize_a(ptr %p, i64 %n, ptr %q) minsize {
  store i64 11, ptr %q
  store i64 22, ptr %q
  store i64 33, ptr %q
  call void @llvm.zeroize.p0.i64(ptr %p, i64 %n)
  store i64 44, ptr %q
  ret i64 7
}

define i64 @zeroize_b(ptr %p, i64 %n, ptr %q) minsize {
  store i64 11, ptr %q
  store i64 22, ptr %q
  store i64 33, ptr %q
  call void @llvm.zeroize.p0.i64(ptr %p, i64 %n)
  store i64 44, ptr %q
  ret i64 9
}

define i64 @zeroize_c(ptr %p, i64 %n, ptr %q) minsize {
  store i64 11, ptr %q
  store i64 22, ptr %q
  store i64 33, ptr %q
  call void @llvm.zeroize.p0.i64(ptr %p, i64 %n)
  store i64 44, ptr %q
  ret i64 13
}

define i64 @memset_a(ptr %p, ptr %q) minsize {
  store i64 55, ptr %q
  store i64 66, ptr %q
  store i64 77, ptr %q
  call void @llvm.memset.p0.i64(ptr %p, i8 0, i64 64, i1 true)
  store i64 88, ptr %q
  ret i64 7
}

define i64 @memset_b(ptr %p, ptr %q) minsize {
  store i64 55, ptr %q
  store i64 66, ptr %q
  store i64 77, ptr %q
  call void @llvm.memset.p0.i64(ptr %p, i8 0, i64 64, i1 true)
  store i64 88, ptr %q
  ret i64 9
}

define i64 @memset_c(ptr %p, ptr %q) minsize {
  store i64 55, ptr %q
  store i64 66, ptr %q
  store i64 77, ptr %q
  call void @llvm.memset.p0.i64(ptr %p, i8 0, i64 64, i1 true)
  store i64 88, ptr %q
  ret i64 13
}

;--- ptr64.ll
declare void @llvm.zeroize.p272.i32(ptr addrspace(272), i32)

define void @zeroize_ptr64(ptr addrspace(272) %p) {
  call void @llvm.zeroize.p272.i32(ptr addrspace(272) %p, i32 16)
  ret void
}

;--- count32.ll
declare void @llvm.zeroize.p0.i64(ptr, i64)

;; 2^32, one past what %ecx can hold.
define void @constant_too_large(ptr %p) {
  call void @llvm.zeroize.p0.i64(ptr %p, i64 4294967296)
  ret void
}

;; Not known, so nothing can be shown about it.
define void @unknown(ptr %p, i64 %n) {
  call void @llvm.zeroize.p0.i64(ptr %p, i64 %n)
  ret void
}

;; Wider than %ecx and with no register of its own on any of these targets.
;; It is not narrower than the index type, so nothing widens it first.
declare void @llvm.zeroize.p0.i48(ptr, i48)

define void @unknown_odd_width(ptr %p, i48 %n) {
  call void @llvm.zeroize.p0.i48(ptr %p, i48 %n)
  ret void
}

;--- reserved-edi.ll
declare void @llvm.zeroize.p0.i32(ptr, i32)

@gp = external global ptr

;; The destination is loaded so that GlobalISel can form it on x32, where it
;; cannot take a pointer argument under the C convention.
define void @reserved(i32 %n) "target-features"="+reserve-edi" {
  %p = load ptr, ptr @gp
  call void @llvm.zeroize.p0.i32(ptr %p, i32 %n)
  ret void
}

;--- lower32.ll
declare void @llvm.zeroize.p0.i32(ptr, i32)
declare void @llvm.zeroize.p1.i32(ptr addrspace(1), i32)
declare void @llvm.zeroize.p270.i32(ptr addrspace(270), i32)
declare void @llvm.zeroize.p271.i32(ptr addrspace(271), i32)
declare void @llvm.zeroize.p0.i64(ptr, i64)
declare void @llvm.zeroize.p0.i128(ptr, i128)

@gp = external global ptr

;; regcall hands the pointer over in a register. GlobalISel cannot take a
;; pointer argument any other way on x32, or one outside address space 0 from
;; the stack on 32-bit x86, and neither limit has to do with llvm.zeroize.
define x86_regcallcc void @flat(ptr %p) {
  call void @llvm.zeroize.p0.i32(ptr %p, i32 16)
  ret void
}

define x86_regcallcc void @user_defined(ptr addrspace(1) %p) {
  call void @llvm.zeroize.p1.i32(ptr addrspace(1) %p, i32 16)
  ret void
}

define x86_regcallcc void @ptr32_sptr(ptr addrspace(270) %p) {
  call void @llvm.zeroize.p270.i32(ptr addrspace(270) %p, i32 16)
  ret void
}

define x86_regcallcc void @ptr32_uptr(ptr addrspace(271) %p) {
  call void @llvm.zeroize.p271.i32(ptr addrspace(271) %p, i32 16)
  ret void
}

define void @wide_count_that_fits() {
  %p = load ptr, ptr @gp
  call void @llvm.zeroize.p0.i64(ptr %p, i64 32)
  ret void
}

;; 2^32 - 1, all of %ecx.
define void @widest_count_that_fits() {
  %p = load ptr, ptr @gp
  call void @llvm.zeroize.p0.i64(ptr %p, i64 4294967295)
  ret void
}

define void @wider_count_that_fits() {
  %p = load ptr, ptr @gp
  call void @llvm.zeroize.p0.i128(ptr %p, i128 48)
  ret void
}

declare void @llvm.zeroize.p0.i1(ptr, i1)
declare void @llvm.zeroize.p0.i17(ptr, i17)

define void @one_bit_count() {
  %p = load ptr, ptr @gp
  call void @llvm.zeroize.p0.i1(ptr %p, i1 true)
  ret void
}

define void @odd_width_count(i17 %n) {
  %p = load ptr, ptr @gp
  call void @llvm.zeroize.p0.i17(ptr %p, i17 %n)
  ret void
}

;--- outliner32.ll
declare void @llvm.zeroize.p0.i32(ptr nocapture writeonly, i32)
declare void @llvm.memset.p0.i32(ptr nocapture writeonly, i8, i32, i1)

define i64 @zeroize_a(ptr %p, i32 %n, ptr %q) minsize {
  store i64 11, ptr %q
  store i64 22, ptr %q
  store i64 33, ptr %q
  call void @llvm.zeroize.p0.i32(ptr %p, i32 %n)
  store i64 44, ptr %q
  ret i64 7
}

define i64 @zeroize_b(ptr %p, i32 %n, ptr %q) minsize {
  store i64 11, ptr %q
  store i64 22, ptr %q
  store i64 33, ptr %q
  call void @llvm.zeroize.p0.i32(ptr %p, i32 %n)
  store i64 44, ptr %q
  ret i64 9
}

define i64 @zeroize_c(ptr %p, i32 %n, ptr %q) minsize {
  store i64 11, ptr %q
  store i64 22, ptr %q
  store i64 33, ptr %q
  call void @llvm.zeroize.p0.i32(ptr %p, i32 %n)
  store i64 44, ptr %q
  ret i64 13
}

define i64 @memset_a(ptr %p, ptr %q) minsize {
  store i64 55, ptr %q
  store i64 66, ptr %q
  store i64 77, ptr %q
  call void @llvm.memset.p0.i32(ptr %p, i8 0, i32 64, i1 true)
  store i64 88, ptr %q
  ret i64 7
}

define i64 @memset_b(ptr %p, ptr %q) minsize {
  store i64 55, ptr %q
  store i64 66, ptr %q
  store i64 77, ptr %q
  call void @llvm.memset.p0.i32(ptr %p, i8 0, i32 64, i1 true)
  store i64 88, ptr %q
  ret i64 9
}

define i64 @memset_c(ptr %p, ptr %q) minsize {
  store i64 55, ptr %q
  store i64 66, ptr %q
  store i64 77, ptr %q
  call void @llvm.memset.p0.i32(ptr %p, i8 0, i32 64, i1 true)
  store i64 88, ptr %q
  ret i64 13
}
