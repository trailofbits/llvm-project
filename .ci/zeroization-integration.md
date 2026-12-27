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

## Instruction selection

The target regression tests invoke llc and FileCheck directly. They disable
FastISel, forbid GlobalISel fallback and use SelectionDAG alone for inputs
that require fallback. Run them with the built targets available locally.

```sh
build/bin/llvm-lit -sv llvm/test/CodeGen/{AArch64,ARM,X86}/zeroize-isel.ll
```

Run the broader delivery matrix separately with the same build's tools.

```sh
PATH="$PWD/build/bin:$PATH" python3 .ci/check_zeroization_isel.py
```

Both selectors use the same assembly checks and expected diagnostics. The
ordinary-return, stack-loop, optional-tail, register-policy and control cases
run at llc levels 0–3 and at level 2 with the IR size attributes for Os and
Oz. These are backend checks only. Inline assembly, cleanup, guaranteed tail
calls and musttail diagnostics run at level 2. Use `--arch thumbv7` or
`--case musttail` to narrow the run.

FastISel is disabled. A line marked `FALLBACK` means SelectionDAG handled
the function after GlobalISel declined it. Record these separately from
strict GlobalISel results. The driver allows diagnosed fallback for ARM32
invoke, x86-64 tailcc, and x86-64 and ARM32 inline assembly. All other
GlobalISel runs abort on fallback.

The lit tests check the musttail diagnostic with both selectors on AArch64
and with SelectionDAG on x86-64, ARM and Thumb-2. The delivery matrix also
requires the pending GlobalISel diagnostic on those three targets and exits
nonzero if it is missing.
