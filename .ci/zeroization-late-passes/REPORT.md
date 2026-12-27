# Issue 97 — late backend transformations

Local verification on 2026-12-26. The delivery branch was e4b452b5a5054a3d33ab4ac178e1fee41652ecc9. The test llc was relinked using the changed backend sources from that revision and existing build artifacts. This was not a clean delivery build. No open PRs were applied.
The llc SHA-256 was 2b575a45338589b5bdb5122549e9cc8ca7e86fa679104e380489d608f622c13f.

No tested exit showed sensitive state returning after clearing. This supports a regression check on the tested revision. It does not establish coverage of every exit on the eventual delivery commit.

## Evidence from the original local run

Paths refer to the original local evidence directory. Generated artifacts and the separate lit log are excluded from version control.

- 182 existing target lit regressions passed (lit.log). The filter selected verify-zeroiz, zeroize- and zero-call-used-regs tests under ARM, AArch64 and X86, excluding the new selector PR.
- 80 ELF objects in runs/. Four targets, two forced selectors without fallback, ten modes. O0–O3 and backend size variants (O2 with optsize or optsize plus minsize), top-down and bottom-up stress scheduling, a post-RA scheduler request, and post-PEI dead-mi-elimination plus machine-cp replay. Scheduler choice can be target-dependent.
- 640/640 primary emulations passed (results.json). Small frame, 512-byte loop/REP frame, values live across a modeled call and 18 additional volatile loads across a call to force spills. Two patterns per function. Both integer return probes compute zero. The per-instruction comparison starts after the first zero store, checks for new differences after both executions reached zero, and flags nonzero writes to previously zeroed bytes. Check final GPRs, baseline SIMD, arithmetic flags, SP, preserved registers and the stack from the lowest observed write through the top of the frame. The stack starts filled with nonzero bytes.
- All 16 injected exit corruptions detected (GPR, SIMD, flags and stack on each target, O2 SelectionDAG small). A synthetic trace also tests transient contamination followed by a second clear.
- review.log compares MIR snapshots. Of 64 stress function samples, 58 changed between target expansion and scheduling, including 50 pure order changes in normalized instruction lines. All eight replay objects matched their regular O2 counterparts byte for byte.
- 72 additional objects and 144/144 executions passed exit-state checks (exits.json). O2 and both stress modes on cleanup, C tail and tailcc inputs. Nine compilations reported fallback (six ARM/Thumb cleanup and three x86 tailcc). These are SelectionDAG results. The tail probes request register clearing only. An ordinary call is checked at the eventual return, a jump at the outgoing transfer. ARM/Thumb GlobalISel emitted a call/return even for tailcc, unlike SelectionDAG. Track this separately. Compare exits/arm-{0,1}-O2-tail/disasm. AArch64 upper V8–V15 clearing is required for C and fast conventions, not tailcc.
- Each run folder contains commands, disassembly, object, SHA-256 and logs. Primary runs include passes.log. Replay folders also include pre.mir and post.mir.

## Scope

The emulator executes relocatable machine code with calls modeled. Cleanup redirects the throwing call to the landing pad immediately following the normal return. Checks stop at the outgoing resume call or the branch to the cleanup carrier/thunk. ABI argument and control registers are accounted for. This does not run a real unwinder, execute the whole helper or validate linked addresses. Coverage does not extend to every hardening mode, x87 data, scalable or wider vectors, all register policies, all paths or arbitrary inputs. Final release verification should repeat on the delivery build.
