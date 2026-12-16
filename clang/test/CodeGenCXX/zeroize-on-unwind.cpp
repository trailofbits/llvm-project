// REQUIRES: x86-registered-target, aarch64-registered-target
// RUN: %clang_cc1 -triple x86_64-unknown-linux-gnu -fcxx-exceptions -fexceptions \
// RUN:   -emit-llvm -o - %s | FileCheck %s --check-prefixes=EH,O0
// RUN: %clang_cc1 -triple x86_64-unknown-linux-gnu -fcxx-exceptions -fexceptions \
// RUN:   -O2 -emit-llvm -o - %s | FileCheck %s --check-prefix=EH
// RUN: %clang_cc1 -triple x86_64-unknown-linux-gnu -fcxx-exceptions -fexceptions \
// RUN:   -O2 -mllvm -verify-machineinstrs -S -o - %s \
// RUN:   | FileCheck %s --check-prefix=X86
// RUN: %clang_cc1 -triple x86_64-unknown-linux-gnu -DNOEH -O2 -emit-llvm -o - %s \
// RUN:   | FileCheck %s --check-prefix=NOEH
// RUN: not %clang_cc1 -triple x86_64-unknown-linux-gnu -fcxx-exceptions \
// RUN:   -fexceptions -DX86_UNSUPPORTED -O2 -S -o /dev/null %s 2>&1 \
// RUN:   | FileCheck %s --check-prefix=X86-REJECTED
// RUN: %clang_cc1 -triple aarch64-unknown-linux-gnu -fcxx-exceptions -fexceptions \
// RUN:   -O2 -emit-llvm -o - %s | FileCheck %s --check-prefix=EH
// RUN: %clang_cc1 -triple aarch64-unknown-linux-gnu -fcxx-exceptions -fexceptions \
// RUN:   -O2 -mllvm -verify-machineinstrs -S -o - %s \
// RUN:   | FileCheck %s --check-prefix=A64
// RUN: %clang --target=aarch64-linux-gnu -fexceptions -fasynchronous-unwind-tables \
// RUN:   -O2 -mllvm -trap-unreachable -mllvm -verify-machineinstrs -S -o - %s \
// RUN:   | FileCheck %s --check-prefixes=A64,TRAP
// RUN: %clang --target=aarch64-linux-gnu -march=armv9-a -fexceptions -O2 \
// RUN:   -mllvm -verify-machineinstrs -S -o - %s | FileCheck %s --check-prefixes=A64,SVE
// RUN: %clang --target=aarch64-linux-gnu -march=armv8-a+sme -fexceptions -O2 \
// RUN:   -mllvm -verify-machineinstrs -S -o - %s | FileCheck %s --check-prefix=A64
// RUN: not %clang_cc1 -triple aarch64-unknown-linux-gnu -fcxx-exceptions \
// RUN:   -fexceptions -target-feature +reserve-x21 -DDIRECT_ONLY -O2 -S -o /dev/null %s 2>&1 \
// RUN:   | FileCheck %s --check-prefix=A64-REJECTED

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
// The landing pad follows the ordinary return, so a store matched after retq
// is the exceptional path's own.
// X86-LABEL: direct:
// X86: callq may_throw
// X86: movq $0, (%rsp)
// X86: retq
// X86: movq %rax, %rdi
// X86: movq $0, (%rsp)
// X86-NOT: %rsp
// X86-NOT: {{%[er]?dil?}}
// X86: callq _Unwind_Resume
// A64-LABEL: direct:
// A64: bl may_throw
// A64: ret
// A64: stp xzr, xzr,
// A64: adrp x1, .Lzeroize_resume_[[CONT:[0-9]+]]
// A64-NEXT: add x1, x1, :lo12:.Lzeroize_resume_[[CONT]]
// SVE: pfalse [[PRED:p[0-9]+]].b
// SVE: wrffr [[PRED]].b
// A64: msr NZCV, xzr
// A64-NEXT: b .Lzeroize_resume_thunk[[HELPER:[0-9]+]]
// TRAP-NEXT: brk #{{(0x)?}}1
// A64: .Lzeroize_resume_thunk[[HELPER]]:
// A64: bl _Unwind_Resume
// A64-REJECTED: error: AArch64 stack clearing does not support
// NOEH-LABEL: define{{.*}} @direct()
// NOEH-NOT: personality
// NOEH: call{{.*}} @may_throw()
// NOEH-NOT: landingpad
// NOEH: ret i32

// Only direct() may trigger the reserved-X21 diagnostic.
#ifndef DIRECT_ONLY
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
// These labels end the range of the direct() assembly checks.
// X86-LABEL: indirect:
// A64-LABEL: indirect:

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

#ifndef NOEH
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
// X86-LABEL: typed_catch:
// X86: movq $0, (%rsp)
// X86: retq
// X86: callq __cxa_rethrow
// X86: callq __cxa_end_catch
// X86: movq $0, (%rsp)
// X86-NEXT: movq $0, 8(%rsp)
// X86-NEXT: movq $0, 16(%rsp)
// X86-NOT: %rsp
// X86-NOT: {{%[er]?dil?}}
// X86: callq _Unwind_Resume
// The rethrow and the resume need separate traps because their CFI differs.
// TRAP-LABEL: typed_catch:
// TRAP: bl __cxa_rethrow
// TRAP: brk #{{(0x)?}}1
// TRAP: stp xzr, xzr,
// TRAP: msr NZCV, xzr
// TRAP-NEXT: b .Lzeroize_resume_thunk
// TRAP-NEXT: brk #{{(0x)?}}1
// TRAP: bl _Unwind_Resume

extern "C" [[clang::zeroize_on_return]] int catch_all() {
  volatile int local = 42;
  try {
    return may_throw() + local;
  } catch (...) {
    return local;
  }
}

// The handler returns through the cleared epilogue. An exception thrown
// while ending the catch resumes through a cleared frame.
// X86-LABEL: catch_all:
// TRAP-LABEL: catch_all:
// X86: movq $0, (%rsp)
// X86-NEXT: movq $0, 8(%rsp)
// X86-NEXT: movq $0, 16(%rsp)
// X86: retq
// X86: callq __cxa_begin_catch
// X86: callq __cxa_end_catch
// X86: jmp
// X86: movq $0, (%rsp)
// X86-NEXT: movq $0, 8(%rsp)
// X86-NEXT: movq $0, 16(%rsp)
// X86-NOT: %rsp
// X86-NOT: {{%[er]?dil?}}
// X86: callq _Unwind_Resume
#endif

#ifdef X86_UNSUPPORTED
extern "C" void use_buffer(void *) noexcept;
extern "C" [[clang::zeroize_on_return]] int realigned_frame() {
  alignas(64) unsigned char buffer[64];
  use_buffer(buffer);
  return may_throw();
}

// X86-REJECTED: error: X86 stack clearing does not support this frame
#endif

[[clang::zeroize_on_return, clang::noinline]] static int internal_cleanup() {
  volatile int local = 42;
  return may_throw() + local;
}

extern "C" int call_internal() {
  return internal_cleanup();
}

// This label also ends the range of the catch_all() checks.
// X86-LABEL: call_internal:
// EH-LABEL: define{{.*}} @call_internal()
// EH: call{{.*}} @_ZL16internal_cleanupv()
// EH-LABEL: define internal {{(noundef )?}}i32 @_ZL16internal_cleanupv()
// EH-SAME: personality ptr @__gxx_personality_v0
// EH: invoke{{.*}} @may_throw()
// EH: call void @llvm.sideeffect()
// EH: resume { ptr, i32 }
#endif // DIRECT_ONLY
