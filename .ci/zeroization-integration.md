# P1.4 zeroization integration

The combined `[[clang::zeroize_on_return]]` request is exercised on x86-64 LP64
ELF, AArch64 LP64 ELF, and ARMv7-A/R ELF in ARM and Thumb-2 modes. The
[Clang attribute reference](../clang/include/clang/Basic/AttrDocs.td) and
[LLVM language reference](../llvm/docs/LangRef.md) specify supported exit
protocols, register coverage, and frame limits.

| Case | Expected behavior | Evidence |
| --- | --- | --- |
| Ordinary and early returns | Clear the owned frame and selected register and flag state, preserving ABI results and incoming callee-saved values | `clang/test/CodeGen/zeroize-on-return-object.c` and the target CodeGen tests |
| IR optimizations and LTO | Preserve the clearing requirements. A protected callee stays out of an unprotected caller | `llvm/test/Transforms/Inline`, `llvm/test/Transforms/GlobalOpt`, and `clang/test/Driver/zeroize-on-return-lto.c` |
| Late machine passes | Preserve mandatory clears, their placement, and ABI state through the target transfer | Target CodeGen tests, the AArch64 expensive-checks job, and native x86-64 residue checks |
| Tail transfers | Preserve the epilogue for stack or flag requests. Diagnose mandatory tail transfers and preserve permitted register-only tail calls | LLVM target CodeGen and tail-recursion tests |
| Inline assembly | Check compiler-visible frame effects and exits. ABI-conforming assembly must declare effects and use compiler-visible successors | Clang and LLVM CodeGen regressions |
| GNU C++ exceptions | Preserve catches, destructors and caller state. Wipe supported frames before exceptional transfer | Clang C++ CodeGen and the three cleanup probes in fork CI |
| Non-local transfers | A normal return after `setjmp` still clears. A `longjmp` that bypasses the epilogue is outside the guarantee | LLVM target CodeGen and the Clang attribute reference |

Run the fork workflow at the revision intended for delivery. It checks full
LLVM and Clang, the frozen register-clearing fixtures, native x86-64 residue,
AArch64 SVE and cleanup state, and ARM32 cleanup state. The linked ELF
regression uses Full LTO at `-O3` and ThinLTO at `-Oz` with the in-tree LLD.
The Arm CI probes use QEMU. Record hardware results separately with their
compiler SHA and target features. The workflow retains logs and probe artifacts
for the tested SHA.
