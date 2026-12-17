// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
#include <cstdio>

extern "C" {
const volatile unsigned char *ces_unwind_buffer;
unsigned char ces_unwind_sample[64];
unsigned ces_unwind_visits;
int ces_transparent_unwind(int);
int ces_residue_control(int);
#ifdef CES_HAVE_PROTECTED
int ces_generated_cleanup(int);
#endif
}

struct Exception {
  int value;
};

static unsigned CleanupCalls;

extern "C" int ces_unwind_action(int mode) {
  // Establish that the frame still holds the pattern before unwinding.
  for (unsigned i = 0; i < sizeof(ces_unwind_sample); ++i) {
    if (ces_unwind_buffer[i] != 0xa5) {
      std::printf("FAIL unexpected frame byte before unwind at offset %u\n", i);
      return -1;
    }
  }
  if (mode)
    throw Exception{37};
  return 23;
}

extern "C" void ces_explicit_cleanup() noexcept { ++CleanupCalls; }

static bool check(const char *name, int (*invoke)(int), unsigned resumes,
                  unsigned cleanups, unsigned char byte) {
  if (invoke(0) != 23 || ces_unwind_visits != 0 || CleanupCalls != cleanups) {
    std::printf("FAIL %s normal return\n", name);
    return false;
  }
  CleanupCalls = 0;
  for (auto &entry : ces_unwind_sample)
    entry = 0x7f;

  try {
    invoke(1);
    std::printf("FAIL %s missing exception\n", name);
    return false;
  } catch (const Exception &exception) {
    if (exception.value != 37 || ces_unwind_visits != resumes ||
        CleanupCalls != cleanups) {
      std::printf("FAIL %s value or cleanup counts\n", name);
      return false;
    }
  }

  for (unsigned char entry : ces_unwind_sample) {
    if (entry != byte) {
      std::printf("FAIL %s unexpected frame byte %u\n", name,
                  static_cast<unsigned>(entry));
      return false;
    }
  }

  std::printf("PASS %s resumes=%u byte=%u\n", name, resumes,
              static_cast<unsigned>(byte));
  CleanupCalls = 0;
  ces_unwind_visits = 0;
  return true;
}

int main() {
  if (!check("unprotected transparent unwind", ces_transparent_unwind, 0, 0,
             0x7f))
    return 1;
  if (!check("unprotected explicit cleanup", ces_residue_control, 1, 1, 0xa5))
    return 1;
#ifdef CES_HAVE_PROTECTED
  if (!check("protected implicit cleanup", ces_generated_cleanup, 1, 0, 0))
    return 1;
#endif
  return 0;
}
