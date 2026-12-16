; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs < %s | FileCheck %s
; RUN: llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs < %s | FileCheck %s
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs \
; RUN:   -stop-after=prolog-epilog < %s | FileCheck %s --check-prefix=MIR
; RUN: llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs \
; RUN:   -stop-after=prolog-epilog < %s | FileCheck %s --check-prefix=MIR
; The carrier traps after the runtime call. PEI consumes at most one
; matching trap when replacing the original call with a barrier branch.
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -trap-unreachable \
; RUN:   -verify-machineinstrs -stop-after=prolog-epilog < %s | FileCheck %s --check-prefix=MIR --implicit-check-not=TRAP
; RUN: llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon -trap-unreachable \
; RUN:   -verify-machineinstrs -stop-after=prolog-epilog < %s | FileCheck %s --check-prefix=MIR --implicit-check-not=TRAP
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -trap-unreachable \
; RUN:   -save-temp-labels -stop-before=prolog-epilog %s -o %t-trap.mir
; RUN: sed 's/TRAP$/HINT 0, 14, $noreg/' %t-trap.mir > %t-continuation.mir
; RUN: not llc -start-before=prolog-epilog %t-continuation.mir -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERROR
; RUN: sed '/TRAP$/p' %t-trap.mir > %t-duplicate.mir
; RUN: not llc -start-before=prolog-epilog %t-duplicate.mir -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERROR
; Stop after PEI so the deliberately invalid Thumb instruction never reaches
; the ARM assembly printer.
; RUN: sed 's/TRAP$/tTRAP/' %t-trap.mir > %t-wrong-mode.mir
; RUN: not llc -start-before=prolog-epilog -stop-after=prolog-epilog \
; RUN:   %t-wrong-mode.mir -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERROR
; A core with a return-address predictor selects the call that does not return
; as "mov lr, pc; b" in ARM mode. That form is the same exit.
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -mcpu=cortex-a9 \
; RUN:   -stop-before=prolog-epilog < %s | FileCheck %s --check-prefix=NOLINK
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -mcpu=cortex-a9 \
; RUN:   -verify-machineinstrs < %s | FileCheck %s
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -mcpu=cortex-a9 \
; RUN:   -verify-machineinstrs -stop-after=prolog-epilog < %s \
; RUN:   | FileCheck %s --check-prefix=MIR
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs -filetype=obj < %s -o %t.o
; RUN: llvm-readobj --unwind %t.o | FileCheck %s --check-prefix=UNWIND
; The address pairs are resolved by the assembler, so "no-movt" objects still
; carry no MOVW/MOVT relocation.
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon,+no-movt -filetype=obj < %s -o %t.nomovt.o
; RUN: llvm-readobj -r %t.nomovt.o \
; RUN:   | FileCheck %s --check-prefix=NOMOVT --implicit-check-not=MOVW --implicit-check-not=MOVT
; RUN: llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon,+no-movt -filetype=obj < %s -o %t.nomovt.thumb.o
; RUN: llvm-readobj -r %t.nomovt.thumb.o \
; RUN:   | FileCheck %s --check-prefix=NOMOVT --implicit-check-not=MOVW --implicit-check-not=MOVT
; RUN: sed 's/\[6 x i32\]/[54 x i32]/g' %s | llc -mtriple=armv7-linux-gnueabihf \
; RUN:   -mattr=+neon -verify-machineinstrs | FileCheck %s --check-prefix=LIMIT
; RUN: sed 's/\[6 x i32\]/[56 x i32]/g' %s > %t.large
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon %t.large -o /dev/null 2>&1 \
; RUN:   | FileCheck %s --check-prefix=FRAME-ERROR
; RUN: sed 's/"frame-pointer"="none"/"frame-pointer"="all"/' %s | llc \
; RUN:   -mtriple=armv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs \
; RUN:   | FileCheck %s --check-prefix=FP
; RUN: sed 's/"frame-pointer"="none"/"frame-pointer"="all"/' %s | not llc \
; RUN:   -mtriple=armv7-linux-gnueabihf -mattr=+neon,+aapcs-frame-chain \
; RUN:   -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERROR
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -exception-model=dwarf \
; RUN:   %s -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERROR
; Long-call lowering hides the resume callee from the exit check, and the
; helpers call the runtime directly, so the combination is rejected.
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon,+long-calls %s \
; RUN:   -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERROR
; RUN: not llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon,+long-calls %s \
; RUN:   -o /dev/null 2>&1 | FileCheck %s --check-prefix=ERROR
; Every transfer that does not come back carries a speculation barrier: the
; ordinary return, the branch to the carrier and both personality returns.
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon,+harden-sls-retbr \
; RUN:   -verify-machineinstrs < %s | FileCheck %s --check-prefix=SLS
; RUN: llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon,+harden-sls-retbr \
; RUN:   -verify-machineinstrs < %s | FileCheck %s --check-prefix=SLS
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon,+harden-sls-retbr,+sb \
; RUN:   -verify-machineinstrs < %s | FileCheck %s --check-prefix=SLS-SB
; RUN: sed 's/"frame-pointer"="none"/safestack/' %s > %t.safestack
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon %t.safestack -o /dev/null 2>&1 \
; RUN:   | FileCheck %s --check-prefix=ERROR
; RUN: sed 's/"frame-pointer"="none"/"function-instrument"="xray-always"/' %s > %t.xray
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon %t.xray -o /dev/null 2>&1 \
; RUN:   | FileCheck %s --check-prefix=ERROR
; RUN: sed 's/@cleanup(i32 %value)/@cleanup(i32 %value, ...)/' %s > %t.vararg
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon %t.vararg -o /dev/null 2>&1 \
; RUN:   | FileCheck %s --check-prefix=ERROR
; RUN: sed 's/landingpad { ptr, i32 } cleanup/landingpad { ptr, i32 } cleanup catch ptr null/' %s > %t.catch
; RUN: llc -mtriple=armv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs %t.catch -o - \
; RUN:   | FileCheck %s
; RUN: llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon -verify-machineinstrs %t.catch -o - \
; RUN:   | FileCheck %s
; RUN: sed 's/landingpad { ptr, i32 } cleanup/landingpad { ptr, i32 } cleanup filter [0 x ptr] zeroinitializer/' %s > %t.filter
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon %t.filter -o /dev/null 2>&1 \
; RUN:   | FileCheck %s --check-prefix=ERROR
; RUN: not llc -mtriple=thumbv7-linux-gnueabihf -mattr=+neon %t.filter -o /dev/null 2>&1 \
; RUN:   | FileCheck %s --check-prefix=ERROR
; RUN: sed 's/__gxx_personality_v0/custom_personality/g' %s > %t.custom
; RUN: not llc -mtriple=armv7-linux-gnueabihf -mattr=+neon %t.custom -o /dev/null 2>&1 \
; RUN:   | FileCheck %s --check-prefix=ERROR

declare void @action()
declare void @cleanup_event() nounwind
declare i32 @__gxx_personality_v0(...)

; The exit leaves PEI as the branch that is emitted, not as the call it replaces.
; MIR-LABEL: name: cleanup
; MIR-NOT: {{BL|BMOVPCB_CALL}} {{.*}}@__cxa_end_cleanup
; MIR: {{t?}}BX_ZEROIZE_CLEANUP $r12, implicit $sp, implicit $r1, implicit $r2, implicit $r4, implicit $lr
; MIR-NOT: {{BL|BMOVPCB_CALL}} {{.*}}@__cxa_end_cleanup
; MIR-LABEL: name: minimal
; SLS-LABEL: cleanup:
; SLS: bx lr
; SLS-NEXT: dsb sy
; SLS-NEXT: isb sy
; SLS: bx r12
; SLS-NEXT: dsb sy
; SLS-NEXT: isb sy
; SLS: .Larm_zeroize_personality_0:
; SLS: bx lr
; SLS-NEXT: dsb sy
; SLS-NEXT: isb sy
; SLS: .Larm_zeroize_helper_personality_0:
; SLS: bx lr
; SLS-NEXT: dsb sy
; SLS-NEXT: isb sy
; SLS-SB-LABEL: cleanup:
; SLS-SB: bx lr
; SLS-SB-NEXT: sb
; SLS-SB: bx r12
; SLS-SB-NEXT: sb
; SLS-SB: .Larm_zeroize_personality_0:
; SLS-SB: bx lr
; SLS-SB-NEXT: sb
; SLS-SB: .Larm_zeroize_helper_personality_0:
; SLS-SB: bx lr
; SLS-SB-NEXT: sb
; NOMOVT: R_ARM_CALL
; NOLINK: BMOVPCB_CALL @__cxa_end_cleanup

define i32 @cleanup(i32 %value) #0 personality ptr @__gxx_personality_v0 {
entry:
  %words = alloca [6 x i32], align 4
  %slot = getelementptr [6 x i32], ptr %words, i32 0, i32 1
  store volatile i32 %value, ptr %slot
  call void asm sideeffect "", "r,~{memory}"(ptr %words)
  invoke void @action() to label %return unwind label %cleanup
return:
  %result = load volatile i32, ptr %slot
  call void @cleanup_event()
  ret i32 %result
cleanup:
  %exception = landingpad { ptr, i32 } cleanup
  call void @cleanup_event()
  resume { ptr, i32 } %exception
}

attributes #0 = { "zeroize-stack"="used" "zero-call-used-regs"="all-gpr" "zeroize-flags" "frame-pointer"="none" }

; CHECK-LABEL: cleanup:
; CHECK: .save {r4, lr}
; CHECK: .pad #24
; CHECK: bx lr
; CHECK: bl cleanup_event
; CHECK: ldr{{.*}} lr,
; CHECK: ldr{{.*}} r4,
; CHECK: str{{.*}} r3, [r0]
; CHECK: str{{.*}} r3, [r0, #28]
; CHECK: movw r1, :lower16:(.Larm_zeroize_continuation_0-
; CHECK: movt r1, :upper16:(.Larm_zeroize_continuation_0-
; CHECK: movw r12, :lower16:(.Larm_zeroize_carrier_0-
; CHECK: movt r12, :upper16:(.Larm_zeroize_carrier_0-
; CHECK: msr APSR_nzcvq,
; CHECK-NEXT: bx r12
; CHECK: .Larm_zeroize_continuation_0:
; CHECK: .personality .Larm_zeroize_personality_0
; CHECK: .Larm_zeroize_carrier_0:
; CHECK: sub sp, sp, #16
; CHECK: str r4, [sp]
; CHECK: str lr, [sp, #4]
; CHECK: str r2, [sp, #8]
; CHECK: str r1, [sp, #12]
; CHECK: mov r4, sp
; CHECK: bl __cxa_end_cleanup
; CHECK-NEXT: udf #0
; CHECK: .personality .Larm_zeroize_helper_personality_0
; CHECK: .Larm_zeroize_personality_0:
; CHECK: .save {r4, r5, r6, r7, r8, r9, r10, r11, lr}
; CHECK: .pad #60
; CHECK: bl __gxx_personality_v0
; CHECK: cmp r0, #7
; CHECK: bl _Unwind_VRS_Get
; CHECK: cmp r10, #0
; CHECK-NEXT: blt [[FAILURE:.Lcleanup_failure[0-9]+]]
; CHECK-NEXT: mov r0, #7
; CHECK-NEXT: bne [[RETURN:.Lcleanup_return[0-9]+]]
; CHECK: mov r11, r9
; CHECK: str r9, [sp, #36]
; CHECK: bl __gnu_unwind_frame
; CHECK: bl _Unwind_VRS_Set
; CHECK: cmp r11, #0
; CHECK-NEXT: beq [[CARRIER_DONE:.Lcleanup_carrier_done[0-9]+]]
; CHECK-NEXT: and r10, r4, #3
; CHECK-NEXT: cmp r10, #1
; CHECK-NEXT: bne [[CARRIER_DONE]]
; CHECK-NEXT: mov r10, #0
; CHECK-NEXT: str r10, [r11]
; CHECK-NEXT: str r10, [r11, #4]
; CHECK-NEXT: str r10, [r11, #8]
; CHECK-NEXT: str r10, [r11, #12]
; CHECK-NEXT: [[CARRIER_DONE]]:
; CHECK: [[RETURN]]:
; CHECK: ldm r12, {r4, r5, r6, r7, r8, r9, r10, r11, lr}
; CHECK-COUNT-24: str r1, [sp
; CHECK: msr APSR_nzcvq, r1
; CHECK-NEXT: add sp, sp, #96
; CHECK-NEXT: bx lr
; CHECK: .Larm_zeroize_helper_personality_0:
; CHECK: bl _Unwind_VRS_Set
; CHECK: ldm r12, {r4, r5, r6, r7, r8, r9, r10, r11, lr}
; CHECK-COUNT-24: str r1, [sp
; CHECK: msr APSR_nzcvq, r1
; CHECK-NEXT: add sp, sp, #96
; CHECK-NEXT: bx lr
; UNWIND-COUNT-2: vsp = vsp + 60
; LIMIT: .pad #216
; LIMIT: bx r12
; LIMIT: add r8, r9, #240
; FRAME-ERROR: error: {{.*}}ARM cleanup clearing requires the supported fixed frame recipe
; FRAME-ERROR-NOT: Assertion
; ERROR: error: {{.*}}ARM stack clearing does not support
; ERROR-NOT: Assertion

; Nothing here lives in a callee-saved register, so the frame would otherwise
; save only LR and an alignment filler. The carrier still needs an R4 slot.
define void @minimal() #0 personality ptr @__gxx_personality_v0 {
entry:
  invoke void @action() to label %return unwind label %cleanup
return:
  ret void
cleanup:
  %exception = landingpad { ptr, i32 } cleanup
  call void @cleanup_event()
  resume { ptr, i32 } %exception
}

; CHECK-LABEL: minimal:
; CHECK: .save {r4, lr}
; CHECK: movw r12, :lower16:(.Larm_zeroize_carrier_1-
; CHECK: bx r12
; CHECK: .Larm_zeroize_carrier_1:

; A frame pointer addresses its own save slot. The personality redirects R11
; to the private copy of that slot before replaying the unwind recipe.
; FP-LABEL: cleanup:
; FP: .save {r4, r10, r11, lr}
; FP: .setfp r11, sp, #8
; FP: bx r12
; FP: .Larm_zeroize_personality_0:
; FP: str r9, [sp, #28]
; FP: add r10, sp, #36
; FP-NEXT: str r10, [sp, #48]
; FP: mov r2, #11
; FP: bl _Unwind_VRS_Set
; FP: mov r2, #13
; FP: bl _Unwind_VRS_Set
; FP: bl __gnu_unwind_frame
