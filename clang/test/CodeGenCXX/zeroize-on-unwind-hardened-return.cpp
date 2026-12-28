// REQUIRES: aarch64-registered-target || x86-registered-target
// DEFINE: %{compile} = %clang -fexceptions -mllvm -verify-machineinstrs -S -o - %s
// DEFINE: %{lvi} = %{compile} --target=x86_64-linux-gnu -mlvi-cfi
// DEFINE: %{pac} = %{compile} --target=aarch64-linux-gnu -march=armv8.3-a \
// DEFINE:   -mbranch-protection=standard
// RUN: %if x86-registered-target %{ %{lvi} -O0 | FileCheck %s --check-prefix=LVI %}
// RUN: %if x86-registered-target %{ %{lvi} -O2 | FileCheck %s --check-prefix=LVI %}
// RUN: %if aarch64-registered-target %{ %{pac} -O0 | FileCheck %s --check-prefix=PAC %}
// RUN: %if aarch64-registered-target %{ %{pac} -O2 | FileCheck %s --check-prefix=PAC %}

// The same body compiles when the callee cannot throw.
// RUN: %if x86-registered-target %{ %{lvi} -O0 -DNO_THROW | FileCheck %s --check-prefix=LVI %}
// RUN: %if x86-registered-target %{ %{lvi} -O2 -DNO_THROW | FileCheck %s --check-prefix=LVI %}
// RUN: %if aarch64-registered-target %{ %{pac} -O0 -DNO_THROW | FileCheck %s --check-prefix=PAC %}
// RUN: %if aarch64-registered-target %{ %{pac} -O2 -DNO_THROW | FileCheck %s --check-prefix=PAC %}

// SESES implies LVI control-flow integrity.
// RUN: %if x86-registered-target %{ %{compile} --target=x86_64-linux-gnu -mseses \
// RUN:   -mno-lvi-cfi -O2 | FileCheck %s --check-prefix=SESES %}

// A source-level cleanup is still rejected.
// RUN: %if x86-registered-target %{ not %{lvi} -O2 -DDTOR 2>&1 >/dev/null \
// RUN:   | FileCheck %s --check-prefix=LVI-REJECTED %}
// RUN: %if aarch64-registered-target %{ not %{pac} -O2 -DDTOR 2>&1 >/dev/null \
// RUN:   | FileCheck %s --check-prefix=PAC-REJECTED %}

// The definition's branch protection decides. BTI alone keeps the cleanup.
// DEFINE: %{ir} = %clang -fexceptions --target=aarch64-linux-gnu \
// DEFINE:   -march=armv8.3-a -O2 -S -emit-llvm -o - %s
// RUN: %if aarch64-registered-target %{ %{ir} | FileCheck %s --check-prefix=CLEANUP %}
// RUN: %if aarch64-registered-target %{ %{ir} -mbranch-protection=bti \
// RUN:   | FileCheck %s --check-prefix=CLEANUP %}
// RUN: %if aarch64-registered-target %{ %{ir} -mbranch-protection=pac-ret \
// RUN:   | FileCheck %s --check-prefix=SKIPPED %}
// RUN: %if aarch64-registered-target %{ %{ir} \
// RUN:   -DTARGET='"branch-protection=pac-ret"' | FileCheck %s --check-prefix=SKIPPED %}
// RUN: %if aarch64-registered-target %{ %{ir} -mbranch-protection=pac-ret \
// RUN:   -DTARGET='"branch-protection=none"' | FileCheck %s --check-prefix=CLEANUP %}

// Hardened returns drop the implicit unwind cleanup, which backends reject.
// Only the ordinary return is cleared.

#ifdef NO_THROW
extern "C" int callee() noexcept;
#else
extern "C" int callee();
#endif

#ifdef DTOR
extern "C" void record_cleanup() noexcept;
struct Guard {
  ~Guard() { record_cleanup(); }
};
#endif

// The use creates the IR function before the target attribute is visible.
extern "C" [[clang::zeroize_on_return]] int protected_call();
extern "C" int caller() { return protected_call(); }

#ifdef TARGET
__attribute__((target(TARGET)))
#endif
int protected_call() {
#ifdef DTOR
  Guard guard;
#endif
  volatile int local = 42;
  return callee() + local;
}

// GlobalOpt must not make this fastcc, which hardened returns do not support.
[[clang::zeroize_on_return, clang::noinline]] static int local_call() {
  volatile int local = 42;
  return callee() + local;
}
extern "C" int call_local() { return local_call(); }

// LVI-LABEL: protected_call:
// LVI: callq callee
// LVI: movq $0, {{.*}}(%rsp)
// LVI: xorps %xmm15, %xmm15
// LVI: popq %[[RET:r[a-z0-9]+]]
// LVI: lfence
// LVI-NEXT: jmpq *%[[RET]]
// LVI-LABEL: _ZL10local_callv:
// LVI: callq callee
// LVI: movq $0, {{.*}}(%rsp)
// LVI: popq %[[RET:r[a-z0-9]+]]
// LVI: lfence
// LVI-NEXT: jmpq *%[[RET]]

// PAC-LABEL: protected_call:
// PAC: paciasp
// PAC: bl callee
// PAC: stp xzr, xzr, [x{{[0-9]+}}]
// PAC: mov x17, #0
// PAC: msr NZCV, xzr
// PAC-NEXT: retaa
// PAC-LABEL: _ZL10local_callv:
// PAC: paciasp
// PAC: bl callee
// PAC: stp xzr, xzr, [x{{[0-9]+}}]
// PAC: msr NZCV, xzr
// PAC-NEXT: retaa

// SESES-LABEL: protected_call:
// SESES: callq callee
// SESES: movq $0, {{.*}}(%rsp)
// SESES: popq %[[RET:r[a-z0-9]+]]
// SESES: lfence
// SESES-NEXT: jmpq *%[[RET]]
// SESES-LABEL: _ZL10local_callv:
// SESES: popq %[[RET:r[a-z0-9]+]]
// SESES: lfence
// SESES-NEXT: jmpq *%[[RET]]

// LVI-REJECTED: error: X86 stack clearing does not support this frame
// PAC-REJECTED: error: AArch64 stack clearing does not support this frame

// CLEANUP: define{{.*}} @protected_call(){{.*}} personality ptr @__gxx_personality_v0
// CLEANUP: landingpad
// CLEANUP: call void @llvm.sideeffect()
// SKIPPED: define{{.*}} @protected_call()
// SKIPPED-NOT: personality
// SKIPPED-NOT: landingpad
// SKIPPED: ret i32
