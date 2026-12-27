import collections
import re
from pathlib import Path

for item in Path("ok").read_text().splitlines():
    d = Path(item)
    a, g, m = d.name.split("-")
    passes = (d / "passes.log").read_text()
    if m in ("top", "bottom"):
        assert passes.count("(postmisched)") >= 4, d
    if m != "replay":
        assert passes.count("(prolog-epilog)") == 4, d
    for key in [
        "arm-pseudo"
        if a in ("arm", "thumb")
        else "x86-expand-pseudo"
        if a == "x86"
        else "aarch64-expand-pseudo"
    ]:
        if key not in passes:
            raise AssertionError((d, key))
    if m == "replay":
        stats = []
        for f in ("pre", "post"):
            text = (d / (f + ".mir")).read_text()
            stats.append((text.count("spill-slot"), len(re.findall(r"\bCOPY\b", text))))
        print(
            d,
            stats,
            "same object as O2:",
            (d / "test.o").read_bytes()
            == (d.parent / f"{a}-{g}-O2" / "test.o").read_bytes(),
        )

totals = collections.Counter()
for d in Path("runs").glob("*"):
    if d.name.split("-")[-1] not in ("top", "bottom"):
        continue
    logs = (d / "passes.log").read_text()
    parts = re.findall(
        r"IR Dump After .*?\(([^()]+)\) \*\*\*:\n# Machine code for function (\w+):([^#]*(?:#(?! End machine code)[^#]*)*)# End machine code",
        logs,
    )
    byfn = collections.defaultdict(dict)
    for k, n, s in parts:
        byfn[n][k] = s
    assert len(byfn) == 4
    for f, stages in byfn.items():

        def ins(data):
            return [
                re.sub(r"\b(killed|dead|renamable) ", "", i.strip())
                for i in data.splitlines()
                if i.startswith("  ")
                and not i.strip().startswith(("liveins", "successors", "fi#"))
            ]

        a, b = [ins(stages[key]) for key in ("postmisched", "postrapseudos")]
        target = next(
            ins(stages[k])
            for k in ("arm-pseudo", "x86-expand-pseudo", "aarch64-expand-pseudo")
            if k in stages
        )
        totals["functions"] += 1
        totals["changed at target expansion vs postrapseudos"] += target != b
        totals["changed at scheduling vs target expansion"] += target != a
        totals["changed order only"] += target != a and sorted(target) == sorted(a)
print(totals)
