# Late backend zeroization checks

Run from the repository root with a build containing the X86, ARM and
AArch64 backends. Use a fresh output directory for each run.

```sh
python3 -m venv build/late-check-env
. build/late-check-env/bin/activate
python3 -m pip install -r .ci/zeroization-late-passes/requirements.txt
.ci/zeroization-late-passes/verify.sh build/bin build/late-check-results
```

The runner uses llc and llvm-objdump from the specified bin directory.
To test a separately linked compiler, set LLC to its absolute path.
Python assertions must be enabled.

The main matrix builds 80 objects. The first two counts from build.py
are attempted and successful builds. The counts from run.py are emulated
executions and failures (expected 640 and 0). See results.json for failures.
An additional 72 pairs exercise cleanup and tail transfers. Inspect
exits.json for the target, selector (0 for SelectionDAG, 1 for GlobalISel),
mode, input and whether fallback occurred. A fallback is not a strict
GlobalISel pass. Check the disassembly for the actual transfer selected.
The runner checks the state at the selected exit, not tail-call eligibility.

The runs and exits directories retain the object, hash, commands and
disassembly for each configuration. The primary runs also retain MIR
snapshots. The summary in review.log reports scheduling changes and
whether replay produced an identical object. Different encodings alone
are not treated as a failure.

See [the local verification report](REPORT.md) for the original results,
emulation assumptions and limits. The separate LLVM lit run is not part
of this script.
