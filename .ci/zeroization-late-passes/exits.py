import hashlib
import json
import subprocess as sp
from pathlib import Path

from elftools.elf.elffile import ELFFile

from build import LLC, B, modes, targets
from run import compare, execute


def check(a, g, m, k):
    d = Path("exits") / f"{a}-{g}-{m}-{k}"
    d.mkdir(parents=True, exist_ok=True)
    opts = [
        LLC,
        "-mtriple=" + targets[a],
        "-verify-machineinstrs",
        "-fast-isel=0",
        f"-global-isel={g}",
        "-global-isel-abort=2",
    ] + modes[m]
    if a == "x86":
        opts.append("-mattr=+sahf")
    cmd = opts + ["-filetype=obj", k + ".ll", "-o", str(d / "test.o")]
    (d / "cmd.json").write_text(json.dumps(cmd))
    with (d / "compile.log").open("w") as f:
        sp.run(cmd, stderr=f, check=True)
    fallback = "fallback" in (d / "compile.log").read_text()
    with (d / "disasm").open("w") as f:
        sp.run(
            [B / "llvm-objdump", "-dr", "--triple=" + targets[a], d / "test.o"],
            stdout=f,
            check=True,
        )
    (d / "sha256").write_text(hashlib.sha256((d / "test.o").read_bytes()).hexdigest())
    with (d / "test.o").open("rb") as f:
        code = ELFFile(f).get_section_by_name(".text").data()
        traces = [[], []]
        for trace, v in zip(traces, [0xDEADBEEF, 0x2468ACE0]):
            faults, size = execute(a, k, code, v, trace=trace)
            assert not faults, faults
        assert traces[0] and [x for x, _ in traces[0]] == [x for x, _ in traces[1]]
        assert not compare(*traces), compare(*traces)[:3]
    return fallback


if __name__ == "__main__":
    results = []
    for a in targets:
        for g in [0, 1]:
            for m in ["O2", "top", "bottom"]:
                for k in ["cleanup", "tail", "ctail"]:
                    try:
                        results.append([a, g, m, k, check(a, g, m, k)])
                    except Exception as e:
                        print(a, g, m, k, repr(e))
    Path("exits.json").write_text(json.dumps(results, indent=1))
    print(len(results), "pairs passed;", sum(r[-1] for r in results), "fallback")
    raise SystemExit(int(len(results) != len(targets) * 2 * 3 * 3))
