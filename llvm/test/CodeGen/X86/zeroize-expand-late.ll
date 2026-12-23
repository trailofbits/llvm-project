; The clear survives because it is not a store until the very end. Both
; selectors emit an opaque pseudo with no memory operand, it is still that
; pseudo after the whole machine pipeline, and only
; X86AsmPrinter::emitInstruction turns it into a write. Pin those three points.
; MachineOutliner in particular is covered by zeroize-lowering.ll.
;
; There are two pseudos: one for LP64, which uses %rcx and %rdi, and one for
; everything with a 32-bit pointer, which uses %ecx and %edi. Only the bytes
; tell the second one's modes apart, so those are pinned too.

; RUN: split-file %s %t

; RUN: llc -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs \
; RUN:   -stop-after=finalize-isel < %t/lp64.ll | FileCheck %s --check-prefix=SELECTED
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs -global-isel \
; RUN:   -global-isel-abort=1 -stop-after=instruction-select < %t/lp64.ll \
; RUN:   | FileCheck %s --check-prefix=SELECTED
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs \
; RUN:   -stop-before=x86-asm-printer < %t/lp64.ll | FileCheck %s --check-prefix=PREEXPAND
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs -global-isel \
; RUN:   -global-isel-abort=1 -stop-before=x86-asm-printer < %t/lp64.ll \
; RUN:   | FileCheck %s --check-prefix=PREEXPAND
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs < %t/lp64.ll \
; RUN:   | FileCheck %s --check-prefix=EXPANDED
; RUN: llc -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs -global-isel \
; RUN:   -global-isel-abort=1 < %t/lp64.ll | FileCheck %s --check-prefix=EXPANDED

; RUN: llc -mtriple=i386-unknown-linux-gnu -verify-machineinstrs \
; RUN:   -stop-after=finalize-isel < %t/ilp32.ll \
; RUN:   | FileCheck %s --check-prefix=SELECTED32
; RUN: llc -mtriple=i386-unknown-linux-gnu -verify-machineinstrs -global-isel \
; RUN:   -global-isel-abort=1 -stop-after=instruction-select < %t/ilp32.ll \
; RUN:   | FileCheck %s --check-prefix=SELECTED32
; RUN: llc -mtriple=x86_64-unknown-linux-gnux32 -verify-machineinstrs \
; RUN:   -stop-after=finalize-isel < %t/ilp32.ll \
; RUN:   | FileCheck %s --check-prefix=SELECTED32
; RUN: llc -mtriple=x86_64-unknown-linux-gnux32 -verify-machineinstrs \
; RUN:   -global-isel -global-isel-abort=1 -stop-after=instruction-select \
; RUN:   < %t/ilp32.ll | FileCheck %s --check-prefix=SELECTED32
; RUN: llc -mtriple=i386-unknown-linux-gnu -verify-machineinstrs \
; RUN:   -stop-before=x86-asm-printer < %t/ilp32.ll \
; RUN:   | FileCheck %s --check-prefix=PREEXPAND32
; RUN: llc -mtriple=x86_64-unknown-linux-gnux32 -verify-machineinstrs \
; RUN:   -global-isel -global-isel-abort=1 -stop-before=x86-asm-printer \
; RUN:   < %t/ilp32.ll | FileCheck %s --check-prefix=PREEXPAND32
; RUN: llc -mtriple=i386-unknown-linux-gnu -verify-machineinstrs \
; RUN:   -show-mc-encoding < %t/ilp32.ll \
; RUN:   | FileCheck %s --check-prefixes=EXPANDED32,MODE32
; RUN: llc -mtriple=i386-unknown-linux-gnu -verify-machineinstrs -global-isel \
; RUN:   -global-isel-abort=1 -show-mc-encoding < %t/ilp32.ll \
; RUN:   | FileCheck %s --check-prefixes=EXPANDED32,MODE32
; RUN: llc -mtriple=x86_64-unknown-linux-gnux32 -verify-machineinstrs \
; RUN:   -show-mc-encoding < %t/ilp32.ll \
; RUN:   | FileCheck %s --check-prefixes=EXPANDED32,MODEX32
; RUN: llc -mtriple=x86_64-unknown-linux-gnux32 -verify-machineinstrs \
; RUN:   -global-isel -global-isel-abort=1 -show-mc-encoding < %t/ilp32.ll \
; RUN:   | FileCheck %s --check-prefixes=EXPANDED32,MODEX32
; RUN: llc -mtriple=i386-unknown-linux-code16 -verify-machineinstrs \
; RUN:   -show-mc-encoding < %t/ilp32.ll \
; RUN:   | FileCheck %s --check-prefixes=EXPANDED32,MODE16

;; Both selectors hand the clear to the rest of the backend as one pseudo. It
;; carries no memory operand, so nothing downstream has a store to reason about;
;; the end-of-line anchor below is what pins that. The intrinsic node does get
;; one, so that lowering can read the destination address space back off it, but
;; that node is replaced here and the operand does not come with it.
; SELECTED-LABEL: name: zeroize
; SELECTED:         $rcx = COPY
; SELECTED-NEXT:    $rdi = COPY
; SELECTED-NEXT:    ZEROIZE64 implicit-def{{.*}} $eax, implicit-def{{.*}} $rcx, implicit-def{{.*}} $rdi, implicit $rcx, implicit $rdi{{$}}
; SELECTED-NOT:     MOV
; SELECTED-NOT:     STOS

;; Register allocation is over, every pass that could have removed or relocated
;; a store has run, and it is still the pseudo.
; PREEXPAND-LABEL: name: zeroize
; PREEXPAND:         ZEROIZE64
; PREEXPAND-NOT:     MOV32ri
; PREEXPAND-NOT:     STOS

;; Only in the emitted instructions does the write exist.
; EXPANDED-LABEL: zeroize:
; EXPANDED:         movl $0, %eax
; EXPANDED-NEXT:    rep;stosb %al, %es:(%rdi)

;; The same three points for the 32-bit pseudo.
; SELECTED32-LABEL: name: zeroize
; SELECTED32:         $ecx = COPY
; SELECTED32-NEXT:    $edi = COPY
; SELECTED32-NEXT:    ZEROIZE32 implicit-def{{.*}} $eax, implicit-def{{.*}} $ecx, implicit-def{{.*}} $edi, implicit $ecx, implicit $edi{{$}}
; SELECTED32-NOT:     STOS

; PREEXPAND32-LABEL: name: zeroize
; PREEXPAND32:         ZEROIZE32
; PREEXPAND32-NOT:     MOV32ri
; PREEXPAND32-NOT:     STOS

;; The text is the same in every mode and the prefixes are not. x32 needs the
;; address-size prefix to address through %edi and count in %ecx. 16-bit mode
;; needs it too, and an operand-size prefix for the move to write all of %eax.
; EXPANDED32-LABEL: zeroize:
; MODE32:             movl $0, %eax # encoding: [0xb8,0x00,0x00,0x00,0x00]
; MODE32-NEXT:        rep;stosb %al, %es:(%edi) # encoding: [0xf3,0xaa]
; MODEX32:            movl $0, %eax # encoding: [0xb8,0x00,0x00,0x00,0x00]
; MODEX32-NEXT:       rep;stosb %al, %es:(%edi) # encoding: [0xf3,0x67,0xaa]
; MODE16:             movl $0, %eax # encoding: [0x66,0xb8,0x00,0x00,0x00,0x00]
; MODE16-NEXT:        rep;stosb %al, %es:(%edi) # encoding: [0xf3,0x67,0xaa]

;--- lp64.ll
declare void @llvm.zeroize.p0.i64(ptr nocapture writeonly, i64)

define void @zeroize(ptr %p, i64 %n) {
  call void @llvm.zeroize.p0.i64(ptr %p, i64 %n)
  ret void
}

;--- ilp32.ll
declare void @llvm.zeroize.p0.i32(ptr nocapture writeonly, i32)

@gp = external global ptr

;; The destination is loaded so that GlobalISel can form it on x32, where it
;; cannot take a pointer argument under the C convention.
define void @zeroize(i32 %n) {
  %p = load ptr, ptr @gp
  call void @llvm.zeroize.p0.i32(ptr %p, i32 %n)
  ret void
}
