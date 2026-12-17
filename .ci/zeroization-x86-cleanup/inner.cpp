// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
extern "C" const volatile unsigned char *ces_unwind_buffer;
extern "C" int ces_unwind_action(int);
extern "C" void ces_explicit_cleanup() noexcept;

#ifdef CES_EXPLICIT
struct Guard {
  ~Guard() { ces_explicit_cleanup(); }
};
#endif

extern "C"
#ifdef CES_PROTECTED
    __attribute__((zeroize_on_return))
#endif
    __attribute__((noinline)) int CES_FUNCTION(int mode) {
  volatile unsigned char buffer[64];
#ifdef CES_EXPLICIT
  Guard guard;
#endif
  for (auto &byte : buffer)
    byte = 0xa5;
  ces_unwind_buffer = buffer;
  return ces_unwind_action(mode);
}
