import concurrent.futures
import hashlib
import json
import os
import subprocess as sp
from pathlib import Path

B = Path(os.environ["LLVM_BIN"])
LLC = os.environ["LLC"]
targets = dict(
    x86="x86_64-linux-gnu",
    a64="aarch64-linux-gnu",
    arm="armv7-linux-gnueabihf",
    thumb="thumbv7-linux-gnueabihf",
)
modes = {
    "Os": ["-O2"],
    "Oz": ["-O2"],
    "O0": ["-O0"],
    "O1": ["-O1"],
    "O2": ["-O2"],
    "O3": ["-O3"],
    "top": [
        "-O2",
        "-misched-postra",
        "-enable-post-misched",
        "-misched-postra-direction=topdown",
        "-stress-sched",
    ],
    "bottom": [
        "-O2",
        "-misched-postra",
        "-enable-post-misched",
        "-misched-postra-direction=bottomup",
        "-stress-sched",
    ],
    "legacy": [
        "-O2",
        "-misched-postra=false",
        "-enable-post-misched=false",
        "-post-RA-scheduler",
        "-break-anti-dependencies=all",
    ],
    "replay": ["-O2"],
}


def compile_case(key):
    a, g, m = key
    d = Path("runs") / f"{a}-{g}-{m}"
    d.mkdir(parents=True, exist_ok=True)
    llc = [
        LLC,
        "-mtriple=" + targets[a],
        "-verify-machineinstrs",
        "-fast-isel=0",
        f"-global-isel={g}",
        "-global-isel-abort=1",
    ] + modes[m]
    cmds = []

    def run(args, log):
        cmds.append(list(map(str, args)))
        (d / "cmd.json").write_text(json.dumps(cmds, indent=1))
        with (d / log).open("wb") as out:
            sp.run(args, stdout=out, stderr=out, check=True)

    try:
        src = [m + ".ll" if m in ("Os", "Oz") else "test.ll"]
        if m == "replay":
            run(
                llc + ["-stop-after=prolog-epilog", "test.ll", "-o", d / "pre.mir"],
                "pre.log",
            )
            run(
                llc
                + [
                    "-run-pass=dead-mi-elimination,machine-cp",
                    d / "pre.mir",
                    "-o",
                    d / "post.mir",
                ],
                "post.log",
            )
            src = ["-start-after=prolog-epilog", d / "post.mir"]
        run(
            llc
            + src
            + [
                "-print-after=prolog-epilog,postrapseudos,arm-pseudo,aarch64-expand-pseudo,x86-expand-pseudo,postmisched,post-RA-sched",
                "-filetype=obj",
                "-o",
                d / "test.o",
            ],
            "passes.log",
        )
        run(
            [B / "llvm-objdump", "-dr", "--triple=" + targets[a], d / "test.o"],
            "disasm",
        )
        (d / "sha256").write_text(
            hashlib.sha256((d / "test.o").read_bytes()).hexdigest()
        )
        return str(d)
    except sp.CalledProcessError:
        print("FAIL", d, flush=True)


if __name__ == "__main__":
    with concurrent.futures.ThreadPoolExecutor(5) as p:
        out = list(
            p.map(
                compile_case,
                [(a, g, m) for a in targets for g in [0, 1] for m in modes],
            )
        )
    Path("ok").write_text("".join(i + "\n" for i in out if i))
    print(len(out), len(list(filter(bool, out))))
    raise SystemExit(int(not all(out)))
