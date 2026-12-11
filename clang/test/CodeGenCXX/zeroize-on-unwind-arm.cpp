// REQUIRES: arm-registered-target
// DEFINE: %{target} = %clang --target=armv7-linux-gnueabihf -mfpu=neon
// DEFINE: %{compile} = %{target} -O1 -fomit-frame-pointer -mllvm -verify-machineinstrs %s
// RUN: %{compile} -marm -S -emit-llvm -o - | FileCheck %s --check-prefix=EH
// RUN: %{compile} -marm -S -o - | FileCheck %s --check-prefix=ARM
// RUN: %{compile} -mthumb -S -o - | FileCheck %s --check-prefix=ARM
// RUN: %{compile} -marm -S -emit-llvm -fdwarf-exceptions -o - \
// RUN:   | FileCheck %s --check-prefix=DWARF
// RUN: not %{compile} -marm -S -ffixed-r9 -o %t.s 2>&1 \
// RUN:   | FileCheck %s --check-prefix=RESERVED

extern "C" int may_throw();

extern "C" [[clang::zeroize_on_return]] int direct() {
  volatile int local = 42;
  return may_throw() + local;
}

// EH-LABEL: define{{.*}} @direct()
// EH-SAME: personality ptr @__gxx_personality_v0
// EH: invoke{{.*}} @may_throw()
// EH: landingpad { ptr, i32 }
// EH-NEXT: cleanup
// EH: call void @llvm.sideeffect()
// EH: resume { ptr, i32 }

// ARM-LABEL: direct:
// ARM: bl may_throw
// ARM: bx lr
// ARM: movw r12, :lower16:(.Larm_zeroize_carrier_[[CARRIER:[0-9]+]]-
// ARM: msr APSR_nzcvq,
// ARM-NEXT: bx r12
// ARM: .Larm_zeroize_carrier_[[CARRIER]]:
// ARM: bl __cxa_end_cleanup

// DWARF-LABEL: define{{.*}} @direct()
// DWARF-NOT: personality
// DWARF: call{{.*}} @may_throw()
// DWARF-NOT: landingpad
// DWARF: ret i32

extern "C" [[clang::zeroize_on_return]] int catches() {
  volatile int local = 42;
  try {
    return may_throw() + local;
  } catch (long value) {
    return may_throw() + value;
  } catch (...) {
    return may_throw();
  }
}

// EH-LABEL: define{{.*}} @catches()
// EH-SAME: personality ptr @__gxx_personality_v0
// EH: invoke{{.*}} @may_throw()
// EH: landingpad { ptr, i32 }
// EH: catch ptr @_ZTIl
// EH-NEXT: catch ptr null
// EH: invoke{{.*}} @may_throw()
// EH: call void @llvm.sideeffect()
// EH: resume { ptr, i32 }

// ARM-LABEL: catches:
// ARM: bl __cxa_begin_catch
// ARM: bl may_throw
// ARM: bl __cxa_end_catch
// ARM: msr APSR_nzcvq,
// ARM: .Larm_zeroize_carrier_{{[0-9]+}}:
// ARM: bl __cxa_end_cleanup

// RESERVED: error: ARM stack clearing does not support
