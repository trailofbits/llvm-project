// RUN: %clang_cc1 -triple x86_64-unknown-linux-gnu -fcxx-exceptions -fexceptions \
// RUN:   -emit-llvm -o - %s | FileCheck %s --check-prefixes=EH,O0
// RUN: %clang_cc1 -triple x86_64-unknown-linux-gnu -fcxx-exceptions -fexceptions \
// RUN:   -O2 -emit-llvm -o - %s | FileCheck %s --check-prefix=EH
// RUN: %clang_cc1 -triple x86_64-unknown-linux-gnu -fcxx-exceptions -fexceptions \
// RUN:   -O2 -S -o - %s | FileCheck %s --check-prefix=X86
// RUN: %clang_cc1 -triple x86_64-unknown-linux-gnu -O2 -emit-llvm -o - %s \
// RUN:   | FileCheck %s --check-prefix=NOEH

extern "C" int may_throw();
extern "C" int cannot_throw() noexcept;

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
// X86-LABEL: direct:
// X86: callq may_throw
// X86: mov{{[bwlq]}} $0, {{.*}}(%rsp)
// X86: callq _Unwind_Resume
// NOEH-LABEL: define{{.*}} @direct()
// NOEH-NOT: personality
// NOEH: call{{.*}} @may_throw()
// NOEH-NOT: landingpad
// NOEH: ret i32

extern "C" [[clang::zeroize_on_return]] int indirect(int (*fn)()) {
  volatile int local = 42;
  return fn() + local;
}

// EH-LABEL: define{{.*}} @indirect(
// EH-SAME: personality ptr @__gxx_personality_v0
// EH: invoke{{.*}} %{{[^ (]+}}()
// EH: landingpad { ptr, i32 }
// EH-NEXT: cleanup
// EH: call void @llvm.sideeffect()
// EH: resume { ptr, i32 }

extern "C" [[clang::zeroize_on_return]] int nounwind_call() {
  return cannot_throw();
}

// EH-LABEL: define{{.*}} @nounwind_call()
// EH-NOT: personality
// EH: call{{.*}} @cannot_throw()
// EH-NOT: landingpad
// EH: ret i32

extern "C" int unprotected() {
  return may_throw();
}

// EH-LABEL: define{{.*}} @unprotected()
// EH-NOT: personality
// EH: call{{.*}} @may_throw()
// EH-NOT: landingpad
// EH: ret i32

extern "C" [[clang::zeroize_on_return]] int typed_catch() {
  volatile int local = 42;
  try {
    return may_throw() + local;
  } catch (long value) {
    if (value == 1)
      throw;
    return value;
  }
}

// O0-LABEL: define{{.*}} @typed_catch()
// O0: invoke{{.*}} @may_throw()
// O0: landingpad { ptr, i32 }
// O0-NEXT: cleanup
// O0-NEXT: catch ptr @_ZTIl
// O0: invoke void @__cxa_rethrow()
// O0: call{{.*}} @llvm.sideeffect()
// O0: resume { ptr, i32 }

[[clang::zeroize_on_return, clang::noinline]] static int internal_cleanup() {
  volatile int local = 42;
  return may_throw() + local;
}

extern "C" int call_internal() {
  return internal_cleanup();
}

// EH-LABEL: define{{.*}} @call_internal()
// EH: call{{.*}} @_ZL16internal_cleanupv()
// EH-LABEL: define internal {{(noundef )?}}i32 @_ZL16internal_cleanupv()
// EH-SAME: personality ptr @__gxx_personality_v0
// EH: invoke{{.*}} @may_throw()
// EH: call void @llvm.sideeffect()
// EH: resume { ptr, i32 }
