"""Compare the same zeroization contracts with both LLVM instruction selectors."""

import argparse
from pathlib import Path
import subprocess
import sys

CODEGEN = Path(__file__).resolve().parents[1] / "llvm/test/CodeGen"
TARGETS = {
    "x86_64": "X86",
    "aarch64": "A64",
    "armv7": "ARM",
    "thumbv7": "ARM",
}
# llc uses numeric code generation levels. Clang also sets optsize/minsize
# on functions for the two size modes.
LEVELS = {
    "0": ("0", ""),
    "1": ("1", ""),
    "2": ("2", ""),
    "3": ("3", ""),
    "s": ("2", "optsize"),
    "z": ("2", "optsize minsize"),
}
# Only allow fallback for combinations with known translation/legalization
# limitations. Report actual fallback separately from strict successes.
FALLBACK = {
    "asm": {"ARM", "X86"},
    "invalid": {"ARM", "X86"},
    "eh": {"ARM"},
    "guaranteed": {"X86"},
}
ERRORS = ("invalid", "guaranteed", "musttail")
CASES = ["cases", "asm", "eh", *ERRORS]


def check(arch, case, level, global_isel):
    prefix = TARGETS[arch]
    triple = arch + ("-linux-gnueabihf" if prefix == "ARM" else "-linux-gnu")
    if case == "asm":
        target = "AArch64" if prefix == "A64" else prefix
        source = CODEGEN / target / "zeroize-isel.ll"
    else:
        source = CODEGEN / "Inputs/zeroize-isel" / f"{case}.ll"
    ir = source.read_text()
    opt, attrs = LEVELS[level]
    if attrs:
        ir = ir.replace(" = { ", f" = {{ {attrs} ")
    allow = global_isel and prefix in FALLBACK.get(case, ())
    cmd = [
        "llc",
        f"-mtriple={triple}",
        f"-O{opt}",
        "-verify-machineinstrs",
        "-fast-isel=0",
        f"-global-isel={int(global_isel)}",
        f"-global-isel-abort={2 if allow else 1}",
        "-o",
        "-",
    ]
    if prefix == "X86":
        cmd.append("-mattr=+sahf")
    result = subprocess.run(cmd, input=ir, text=True, capture_output=True)
    label = f"{arch} {case} -O{level} {'GlobalISel' if global_isel else 'SelectionDAG'}"
    fallback = "used fallback path" in result.stderr
    if fallback:
        print("FALLBACK", label)
        if not allow:
            return False, fallback
    diagnostic = case in ERRORS
    if result.returncode == (1 if diagnostic else 0):
        command = ["FileCheck", str(source)]
        if not diagnostic and case != "asm":
            command.append(f"--check-prefixes=CHECK,{prefix}")
        output = result.stderr if diagnostic else result.stdout
        if subprocess.run(command, input=output, text=True).returncode == 0:
            return True, fallback
    print("FAIL", label, "exit", result.returncode, file=sys.stderr)
    print(" ".join(cmd), result.stderr, file=sys.stderr)
    return False, fallback


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arch", choices=TARGETS)
    parser.add_argument("--case", nargs="+", choices=CASES)
    args = parser.parse_args()
    results = []
    for arch in [args.arch] if args.arch else TARGETS:
        for case in args.case or CASES:
            for level in LEVELS if case == "cases" else ["2"]:
                for global_isel in (False, True):
                    results.append(check(arch, case, level, global_isel))
    passed, fallback = zip(*results)
    print(f"{sum(passed)}/{len(results)} checks passed, {sum(fallback)} used fallback")
    return int(not all(passed))


if __name__ == "__main__":
    sys.exit(main())
