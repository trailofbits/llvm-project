// REQUIRES: arm-registered-target
// DEFINE: %{target} = %clang --target=armv7-linux-gnueabihf -mfpu=neon
// DEFINE: %{compile} = %{target} -O1 -fomit-frame-pointer -mllvm -verify-machineinstrs %s
// RUN: %{compile} -marm -S -emit-llvm -o - | FileCheck %s --check-prefixes=DIRECT,EH
// RUN: %{compile} -marm -S -o - | FileCheck %s --check-prefix=ARM
// RUN: %{compile} -mthumb -S -o - | FileCheck %s --check-prefix=ARM
// RUN: %{compile} -marm -mllvm -trap-unreachable -S -o - | FileCheck %s --check-prefix=ARM
// RUN: %{compile} -mthumb -mllvm -trap-unreachable -S -o - | FileCheck %s --check-prefix=ARM
// RUN: %{compile} -marm -S -emit-llvm -fdwarf-exceptions -o - \
// RUN:   | FileCheck %s --check-prefix=NO-EHABI
// RUN: not %{compile} -marm -S -ffixed-r9 -DDIRECT_ONLY -o %t.s 2>&1 \
// RUN:   | FileCheck %s --check-prefix=RESERVED

// Use the effective function architecture, including overrides in both directions.
// DEFINE: %{direct} = %clang -O1 -fexceptions -DDIRECT_ONLY -S -emit-llvm %s -o -
// DEFINE: %{v6} = %{direct} --target=armv6-linux-gnueabi
// DEFINE: %{v7} = %{direct} --target=armv7-linux-gnueabi
// RUN: %{v6} -DFEATURES='"arch=cortex-a9"' | FileCheck %s --check-prefix=DIRECT
// RUN: %{v6} -DFEATURES='"armv7-a"' | FileCheck %s --check-prefix=DIRECT
// RUN: %{v6} -DFEATURES='"v8"' | FileCheck %s --check-prefix=DIRECT
// RUN: %{v6} -DFEATURES='"v8.1a"' | FileCheck %s --check-prefix=DIRECT
// RUN: %{v7} -DFEATURES='"arch=arm1136jf-s"' | FileCheck %s --check-prefix=NO-EHABI
// RUN: %{v7} -DFEATURES='"no-v7"' | FileCheck %s --check-prefix=NO-EHABI
// RUN: %{v7} -DFEATURES='"no-thumb2"' | FileCheck %s --check-prefix=NO-EHABI
// RUN: %{v7} -mcpu=swift | FileCheck %s --check-prefix=DIRECT
// RUN: %{v7} -fno-exceptions | FileCheck %s --check-prefix=NO-EHABI
// RUN: %{direct} --target=armv7r-none-eabi | FileCheck %s --check-prefix=DIRECT
// RUN: %{direct} --target=thumbv7m-none-eabi | FileCheck %s --check-prefix=NO-EHABI

// Cortex-A9 retains v7 operations when only the architecture alias is
// disabled. Disabling a prerequisite of v7 operations also disables v7.
// RUN: %{v7} -mcpu=cortex-a9 -DFEATURES='"no-armv7-a"' | FileCheck %s --check-prefix=DIRECT
// RUN: %{v7} -mcpu=cortex-a9 -DFEATURES='"no-v7clrex"' | FileCheck %s --check-prefix=NO-EHABI
// DEFINE: %{a9} = %{compile} -mcpu=cortex-a9 -S
// RUN: %{a9} -marm -DFEATURES='"no-armv7-a"' -o - | FileCheck %s --check-prefix=ARM
// RUN: %{a9} -mthumb -DFEATURES='"no-armv7-a"' -o - | FileCheck %s --check-prefix=ARM
// RUN: %{a9} -marm -DFEATURES='"no-v7clrex"' -DDIRECT_ONLY -o - \
// RUN:   | FileCheck %s --check-prefix=RETURN --implicit-check-not=.Larm_zeroize_carrier_
// RUN: %{a9} -mthumb -DFEATURES='"no-v7clrex"' -DDIRECT_ONLY -o - \
// RUN:   | FileCheck %s --check-prefix=RETURN --implicit-check-not=.Larm_zeroize_carrier_

// The cleanup protocol covers LLVM's C convention only. Clang names another
// one for a pcs attribute, and for every function when the ABI is not the
// default for the triple.
// RUN: %{v7} -DPCS='"aapcs"' | FileCheck %s --check-prefix=OTHER-CC -DCC=arm_aapcscc
// RUN: %{v7} -DPCS='"aapcs-vfp"' | FileCheck %s --check-prefix=OTHER-CC -DCC=arm_aapcs_vfpcc
// RUN: %{direct} --target=armv7-unknown-fuchsia \
// RUN:   | FileCheck %s --check-prefix=OTHER-CC -DCC=arm_aapcs_vfpcc
// DEFINE: %{return} = -DDIRECT_ONLY -S -o - \
// DEFINE:   | FileCheck %s --check-prefix=RETURN --implicit-check-not=.Larm_zeroize_carrier_
// RUN: %{compile} -marm -DPCS='"aapcs"' %{return}
// RUN: %{compile} -mthumb -DPCS='"aapcs"' %{return}
// RUN: %clang --target=armv7-unknown-fuchsia -O1 -mllvm -verify-machineinstrs %s %{return}

extern "C" int may_throw();

#ifdef FEATURES
// Force an IR declaration before the definition supplies its target attribute.
extern "C" [[clang::zeroize_on_return]] int direct();
auto *direct_address = &direct;
#endif

extern "C"
#ifdef FEATURES
__attribute__((target(FEATURES)))
#endif
#ifdef PCS
__attribute__((pcs(PCS)))
#endif
[[clang::zeroize_on_return]] int direct() {
  volatile int local = 42;
  return may_throw() + local;
}

// DIRECT-LABEL: define{{.*}} @direct()
// DIRECT-SAME: personality ptr @__gxx_personality_v0
// DIRECT: invoke{{.*}} @may_throw()
// DIRECT: landingpad { ptr, i32 }
// DIRECT-NEXT: cleanup
// DIRECT: call void @llvm.sideeffect()
// DIRECT: resume { ptr, i32 }

// ARM-LABEL: direct:
// ARM: bl may_throw
// ARM: bx lr
// ARM: movw r12, :lower16:(.Larm_zeroize_carrier_[[CARRIER:[0-9]+]]-
// ARM: msr APSR_nzcvq,
// ARM-NEXT: bx r12
// ARM: .Larm_zeroize_carrier_[[CARRIER]]:
// ARM: bl __cxa_end_cleanup
// ARM-NEXT: udf #0

// NO-EHABI-LABEL: define{{.*}} @direct()
// NO-EHABI-NOT: personality
// NO-EHABI: call{{.*}} @may_throw()
// NO-EHABI-NOT: landingpad
// NO-EHABI: ret i32

// OTHER-CC: define{{.*}} [[CC]] {{.*}}@direct()
// OTHER-CC-NOT: personality
// OTHER-CC: call{{.*}} @may_throw()
// OTHER-CC-NOT: landingpad
// OTHER-CC: ret i32

// RETURN-LABEL: direct:
// RETURN: bl may_throw
// RETURN: mov{{s?}} [[ZERO:r[0-9]+]], #0
// RETURN: str [[ZERO]], [
// RETURN: msr APSR_nzcvq,
// RETURN-NEXT: bx lr

#ifndef DIRECT_ONLY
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
#endif

// RESERVED: error: ARM stack clearing does not support
