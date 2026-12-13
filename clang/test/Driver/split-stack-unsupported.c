// A backend usage error should leave no output file or crash diagnostics
// whether cc1 runs inside the driver or in a separate process.

// REQUIRES: x86-registered-target

// RUN: rm -f %t.o
// RUN: not %clang --target=x86_64-unknown-linux-gnu -fintegrated-cc1 -fsplit-stack -c %s -o %t.o 2>&1 \
// RUN:   | FileCheck %s --implicit-check-not='PLEASE submit a bug report' --implicit-check-not='Stack dump'
// RUN: not ls %t.o
// RUN: not %clang --target=x86_64-unknown-linux-gnu -fno-integrated-cc1 -fsplit-stack -c %s -o %t.o 2>&1 \
// RUN:   | FileCheck %s --implicit-check-not='PLEASE submit a bug report' --implicit-check-not='Stack dump'
// RUN: not ls %t.o
// Without the option the function compiles.
// RUN: %clang --target=x86_64-unknown-linux-gnu -fintegrated-cc1 -c %s -o /dev/null

// CHECK: fatal error: error in backend: Segmented stacks do not support vararg functions.

void use(void *);

int f(int n, ...) {
  char buf[64];
  use(buf);
  return n;
}
