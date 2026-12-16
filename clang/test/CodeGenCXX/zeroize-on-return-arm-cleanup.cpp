// REQUIRES: arm-registered-target
// DEFINE: %{compile} = %clang --target=armv7-linux-gnueabihf -mfpu=neon -O1 -fomit-frame-pointer -mllvm -verify-machineinstrs %s
// RUN: %{compile} -S -marm -o - | FileCheck %s
// RUN: %{compile} -S -mthumb -o - | FileCheck %s
// RUN: %{compile} -mthumb -c -o %t.o
// RUN: not %{compile} -S -ffixed-r9 -o %t.s 2>&1 | FileCheck %s --check-prefix=REJECT
// RUN: %{compile} -S -ffixed-r9 -DNO_THROW -o - | FileCheck %s --check-prefix=ORDINARY
// RUN: %{compile} -S -marm -fno-omit-frame-pointer -o - | FileCheck %s --check-prefixes=FP,FP-ARM
// RUN: %{compile} -S -mthumb -fno-omit-frame-pointer -o - | FileCheck %s --check-prefixes=FP,FP-THUMB
// RUN: %clang --target=armv7-linux-gnueabihf -mfpu=neon -O0 -marm -mllvm -verify-machineinstrs %s -S -o - | FileCheck %s --check-prefixes=FP,FP-ARM
// RUN: %clang --target=armv7-linux-gnueabihf -mfpu=neon -O0 -mthumb -mllvm -verify-machineinstrs %s -S -o - | FileCheck %s --check-prefixes=FP,FP-THUMB
// RUN: %{compile} -S -marm -DWITH_CATCH -o - | FileCheck %s
// RUN: %{compile} -S -mthumb -DWITH_CATCH -o - | FileCheck %s
// RUN: not %{compile} -S -DWITH_CATCH -ffixed-r9 -o %t.s 2>&1 \
// RUN:   | FileCheck %s --check-prefix=REJECT
// RUN: %{compile} -S -DCATCH_RETURN_ONLY -o - | FileCheck %s --check-prefix=CAUGHT
// A source-level cleanup stays rejected outside LLVM's C convention.
// RUN: not %{compile} -S -DPCS='"aapcs"' -o %t.s 2>&1 | FileCheck %s --check-prefix=REJECT

#ifdef NO_THROW
extern "C" void action() noexcept;
#else
extern "C" void action();
#endif
extern "C" void cleanup_event() noexcept;
struct Guard {
  ~Guard() { cleanup_event(); }
};

extern "C"
#ifdef PCS
__attribute__((pcs(PCS)))
#endif
[[clang::zeroize_on_return]] int protected_cleanup(int value) {
#ifdef CATCH_RETURN_ONLY
  try {
    action();
    return value;
  } catch (...) {
    return 7;
  }
#else
  volatile unsigned words[6];
  words[1] = value;
  asm volatile("" : : "r"(words) : "memory");
  Guard guard;
#ifdef WITH_CATCH
  try {
    action();
  } catch (...) {
    action();
  }
#else
  action();
#endif
  return words[1];
#endif
}

// CHECK-LABEL: protected_cleanup:
// CHECK: .save {r4, lr}
// CHECK: bx lr
// CHECK: bl cleanup_event
// CHECK: movw r1, :lower16:(.Larm_zeroize_continuation_0-
// CHECK: movw r12, :lower16:(.Larm_zeroize_carrier_0-
// CHECK: msr APSR_nzcvq,
// CHECK-NEXT: bx r12
// CHECK: .personality .Larm_zeroize_personality_0
// CHECK: .Larm_zeroize_carrier_0:
// CHECK: bl __cxa_end_cleanup
// FP-LABEL: protected_cleanup:
// FP-ARM: .setfp r11, sp
// FP-THUMB: .setfp r7, sp
// FP: bx r12
// FP: .Larm_zeroize_personality_0:
// FP: add r10, sp, #{{[0-9]+}}
// FP-NEXT: str r10, [sp, #48]
// FP-ARM: mov r2, #11
// FP-THUMB: mov r2, #7
// FP: bl _Unwind_VRS_Set
// FP: mov r2, #13
// FP: bl __gnu_unwind_frame
// REJECT: error: ARM stack clearing does not support
// REJECT-NOT: Assertion
// ORDINARY-LABEL: protected_cleanup:
// ORDINARY: msr APSR_nzcvq,
// ORDINARY: bx lr
// ORDINARY-NOT: .Larm_zeroize_

// Returning from the catch still has an ordinary epilogue. Ending the catch
// can also unwind, so Clang emits a cleanup that uses the EHABI carrier.
// CAUGHT-LABEL: protected_cleanup:
// CAUGHT: msr APSR_nzcvq,
// CAUGHT: bx lr
// CAUGHT: bl __cxa_begin_catch
// CAUGHT: bl __cxa_end_catch
// CAUGHT: msr APSR_nzcvq,
// CAUGHT-NEXT: bx r12
// CAUGHT: .Larm_zeroize_carrier_{{[0-9]+}}:
// CAUGHT: bl __cxa_end_cleanup
