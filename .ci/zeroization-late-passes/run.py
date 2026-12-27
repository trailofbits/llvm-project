import hashlib
import json
import sys
from pathlib import Path

import capstone as c
import unicorn as u
from elftools.elf.elffile import ELFFile
from unicorn import arm64_const as a64
from unicorn import arm_const as arm
from unicorn import x86_const as x86


def execute(a, name, code, value, bad="", trace=None):
    x = a == "x86"
    t = a == "thumb"
    b = a == "a64"
    arm32 = not (x or b)
    if x:
        uc = u.Uc(u.UC_ARCH_X86, u.UC_MODE_64)
        cs = c.Cs(c.CS_ARCH_X86, c.CS_MODE_64)
        sp, pc, flag = x86.UC_X86_REG_RSP, x86.UC_X86_REG_RIP, x86.UC_X86_REG_EFLAGS
        mask = 0x8D5
        gpr = [
            getattr(x86, "UC_X86_REG_R" + s) for s in "AX CX DX SI DI 8 9 10 11".split()
        ]
        saved = [getattr(x86, "UC_X86_REG_R" + s) for s in "BX BP 12 13 14 15".split()]
        vec = [x86.UC_X86_REG_XMM0 + i for i in range(16)]
    elif b:
        uc = u.Uc(u.UC_ARCH_ARM64, u.UC_MODE_ARM)
        cs = c.Cs(c.CS_ARCH_ARM64, c.CS_MODE_ARM)
        sp, pc, flag = a64.UC_ARM64_REG_SP, a64.UC_ARM64_REG_PC, a64.UC_ARM64_REG_NZCV
        mask = 0xF0000000
        gpr = [a64.UC_ARM64_REG_X0 + i for i in range(19)]
        saved = [getattr(a64, "UC_ARM64_REG_X" + str(i)) for i in range(19, 30)]
        vec = [a64.UC_ARM64_REG_Q0 + i for i in range(32)]
        lr = a64.UC_ARM64_REG_LR
    else:
        uc = u.Uc(u.UC_ARCH_ARM, u.UC_MODE_THUMB if t else u.UC_MODE_ARM)
        cs = c.Cs(c.CS_ARCH_ARM, c.CS_MODE_THUMB if t else c.CS_MODE_ARM)
        uc.reg_write(arm.UC_ARM_REG_C1_C0_2, 0xF00000)
        uc.reg_write(arm.UC_ARM_REG_FPEXC, 1 << 30)
        sp, pc, flag = arm.UC_ARM_REG_SP, arm.UC_ARM_REG_PC, arm.UC_ARM_REG_CPSR
        mask = 0xF80F0000
        gpr = [arm.UC_ARM_REG_R0 + i for i in (0, 1, 2, 3, 12)]
        saved = [arm.UC_ARM_REG_R0 + i for i in range(4, 12)]
        vec = [arm.UC_ARM_REG_Q0 + i for i in range(16)]
        lr = arm.UC_ARM_REG_LR
    base = 0x10000
    top = 0x28000 - 8 * x
    read = uc.reg_read
    write = uc.reg_write
    uc.mem_map(base, 0x10000)
    uc.mem_map(0x20000, 0x10000)
    uc.mem_write(base, code)
    uc.mem_write(top - 4096, b"\xa7" * 4096)
    write(sp, top)
    if not x:
        write(lr, 0x18000 + t)
    for i, r in enumerate(saved):
        write(r, 0x32100000 + i)
    seed = value * 0x1000000010000000100000001
    for r in gpr:
        write(r, value)
    for r in vec:
        write(r, seed)
    write(flag, (read(flag) & ~mask) | (mask if value & 1 else 0))
    wiping = [False]
    tail = name in ("tail", "ctail")
    eh = name == "cleanup"
    if tail:
        write(gpr[3] if x else gpr[1], 123)
        wiping[0] = True
    mem = {}
    faults = []
    called = []
    low = [top]

    def track(m, access, addr, n, v, data):
        if v == 0:
            wiping[0] = True
        low[0] = min(low[0], addr)
        for i in range(n):
            byte = (v >> (8 * i)) & 255
            if byte and mem.get(addr + i) == 0:
                faults.append("rewrite")
            mem[addr + i] = byte

    uc.hook_add(u.UC_HOOK_MEM_WRITE, track)

    def sink(m, addr, n, data):
        if tail:
            assert read(gpr[4] if x else gpr[0]) == 123
        called.append(addr)
        for r in gpr:
            write(r, value ^ 0x12345678)
        if eh and len(called) == 1:
            write(gpr[0], 0x34560)
            write(pc, landing + t)
            return
        if not x:
            write(lr, addr + n + t)
        write(pc, addr + n + t)

    ins = list(cs.disasm(code, base))
    for i in ins:
        if i.mnemonic in ("call", "bl", "blx"):
            uc.hook_add(u.UC_HOOK_CODE, sink, begin=i.address, end=i.address)
    last = ins[-1]
    if eh:
        ret = next(i for i in ins if i.mnemonic in ("ret", "bx"))
        landing = ret.address + ret.size
        last = next(
            i
            for i in ins
            if i.address >= landing
            and (
                i.mnemonic == "call"
                and i.address == [j.address for j in ins if j.mnemonic == "call"][2]
                if x
                else i.mnemonic == ("b" if b else "bx")
            )
        )
    elif tail:
        assert last.mnemonic in ("b", "b.w", "jmp", "pop", "pop.w", "ret", "bx"), (
            last.mnemonic
        )
    else:
        assert last.mnemonic in ("ret", "bx"), (last.mnemonic, last.op_str)

    def observe(m, addr, n, data):
        if not wiping[0]:
            return
        state = [read(r) for r in gpr] + [read(flag) & mask]
        for j, r in enumerate(vec):
            if arm32 and 4 <= j < 8:
                continue
            state.append(read(r) >> 64 if b and 8 <= j < 16 else read(r))
        trace.append((addr - base, state))

    if trace is not None:
        uc.hook_add(u.UC_HOOK_CODE, observe)
    uc.emu_start(base + t, last.address, count=5000)
    if trace is not None:
        observe(uc, last.address, 0, None)
    ordinary = tail and len(called) > 0
    if ordinary and arm32 and last.mnemonic.startswith("pop"):
        uc.emu_start(last.address + t, 0x18000, count=1)
        assert read(pc) == 0x18000 and read(sp) == top
    else:
        assert (
            read(pc) == last.address
            and (eh or read(sp) == top)
            and (x or read(lr) == 0x18000 + t)
        )
    if tail and not ordinary:
        assert read(gpr[4] if x else gpr[0]) == 123
        gpr.remove(gpr[4] if x else gpr[0])
    if eh:
        if x:
            assert read(gpr[4]) == 0x34560
            gpr.remove(gpr[4])
        elif b:
            assert read(gpr[0]) == 0x34560 and base <= read(gpr[1]) < base + len(code)
            gpr = gpr[2:]
        else:
            assert all(base <= read(gpr[i]) < base + len(code) for i in (1, 4))
            gpr = [gpr[i] for i in (0, 2, 3)]
    assert len(called) == (
        2 if eh else 1 if ordinary else int(name in ("across", "pressure"))
    )
    assert tail or min(mem) < top and max(mem) < top
    if bad == "stack":
        uc.mem_write(low[0], b"\x42")
    if bad == "gpr":
        write(gpr[-1], value)
    if bad == "vector":
        write(vec[0], seed)
    if bad == "flags":
        write(flag, read(flag) | mask)
    if not tail and any(uc.mem_read(low[0], top - low[0])):
        faults.append("stack")
    if any(read(r) for r in gpr):
        faults.append("gpr")
    if any(read(r) != 0x32100000 + i for i, r in enumerate(saved)):
        faults.append("preserved")
    for i, r in enumerate(vec):
        expected = 0
        if b and 8 <= i < 16:
            expected = seed & ((1 << 64) - 1)
        if b and name == "tail" and 8 <= i < 16:
            expected = seed
        if arm32 and 4 <= i < 8:
            expected = seed
        if read(r) != expected:
            faults.append("vector")
            break
    if not tail and read(flag) & mask:
        faults.append("flags")
    return sorted(set(faults)), top - low[0]


def compare(first, second):
    cleared = set()
    faults = set()
    for (pc, left), (_, right) in zip(first, second):
        for j, (x, y) in enumerate(zip(left, right)):
            if x == y == 0:
                cleared.add(j)
            elif j in cleared and x != y:
                faults.add(f"input-dependent state {j} at {pc:x}")
    return sorted(faults)


assert compare([(0, [0]), (4, [42]), (8, [0])], [(0, [0]), (4, [23]), (8, [0])])


def run(d, controls=False):
    a = d.name.split("-")[0]
    assert (
        hashlib.sha256((d / "test.o").read_bytes()).hexdigest()
        == (d / "sha256").read_text()
    )
    with (d / "test.o").open("rb") as f:
        elf = ELFFile(f)
        for name in ["small", "probe", "across", "pressure"]:
            sym = elf.get_section_by_name(".symtab").get_symbol_by_name(name)[0]
            offset = sym["st_value"] & ~1 if a == "thumb" else sym["st_value"]
            code = elf.get_section(sym["st_shndx"]).data()[
                offset : offset + sym["st_size"]
            ]
            traces = []
            for v in [0xDEADBEEF, 0x2468ACE0]:
                try:
                    trace = []
                    errors, size = execute(a, name, code, v, trace=trace)
                    assert trace
                    traces.append(trace)
                    if len(traces) == 2:
                        assert [pc for pc, _ in traces[0]] == [
                            pc for pc, _ in traces[1]
                        ], "mismatched paths"
                        errors.extend(compare(*traces))
                    if controls and name == "small" and v & 1:
                        for bad in ["gpr", "vector", "flags", "stack"]:
                            assert execute(a, name, code, v, bad)[0] == [bad], bad
                    yield [d.name, name, hex(v), size, errors]
                except Exception as e:
                    yield [d.name, name, hex(v), 0, [repr(e)]]


if __name__ == "__main__":
    cases = [Path(s) for s in (sys.argv[1:] or Path("ok").read_text().splitlines())]
    results = [row for d in cases for row in run(d, d.name.endswith("-0-O2"))]
    Path("results.json").write_text(json.dumps(results, indent=1))
    failures = [r for r in results if r[-1]]
    print(len(results), len(failures))
    print(*failures[:12], sep="\n")
    raise SystemExit(int(bool(failures) or not results))
