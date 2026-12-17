// REQUIRES: lld, x86-registered-target
// RUN: split-file %s %t
// DEFINE: %{lto} = %clang --target=x86_64-linux-gnu -std=c23 -msahf -Werror=unknown-attributes -fuse-ld=lld -nostdlib -shared %t/caller.c %t/callee.c
// DEFINE: %{dump} = llvm-objdump -d --no-show-raw-insn --no-print-imm-hex
// RUN: %{lto} -O3 -flto -o %t/full.so
// RUN: %{dump} --disassemble-symbols=plain_caller %t/full.so | FileCheck %s --check-prefix=CALLER
// RUN: %{dump} --disassemble-symbols=protected_leaf %t/full.so | FileCheck %s --check-prefix=CALLEE
// RUN: %{lto} -Oz -flto=thin -o %t/thin.so
// RUN: %{dump} --disassemble-symbols=plain_caller %t/thin.so | FileCheck %s --check-prefix=CALLER
// RUN: %{dump} --disassemble-symbols=protected_leaf %t/thin.so | FileCheck %s --check-prefix=CALLEE

// CALLER-LABEL: <plain_caller>:
// CALLER: callq {{.*}}<protected_leaf>
// CALLER-NOT: sahf
// CALLER: retq

// CALLEE-LABEL: <protected_leaf>:
// CALLEE: movl $42, [[SLOT:-[0-9]+]](%rsp)
// CALLEE: movl $0, [[SLOT]](%rsp)
// Check the argument and an unused vector register. The flags clear alone
// already zeroes its scratch register.
// CALLEE: xorl %edi, %edi
// CALLEE: xorps %xmm0, %xmm0
// CALLEE: sahf
// CALLEE: retq

//--- caller.c
__attribute__((visibility("hidden"))) unsigned protected_leaf(unsigned);

unsigned plain_caller(unsigned state) {
  return 1 + protected_leaf(state);
}

//--- callee.c
[[clang::zeroize_on_return]] __attribute__((visibility("hidden"))) unsigned
protected_leaf(unsigned state) {
  volatile unsigned slot = 42;
  return state;
}
