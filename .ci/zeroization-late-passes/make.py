from pathlib import Path

leaf = Path("probe.ll").read_text()
call = Path("call.ll").read_text()
small = leaf.replace("probe", "small").replace("512", "16")
pressure = call[call.index("define") :].replace("across", "pressure")
loads = "".join(f"  %v{i} = load volatile i32, ptr %p\n" for i in range(18))
ops = "".join(
    f"  %t{i} = xor i32 " + ("%z" if i == 0 else f"%t{i - 1}") + f", %v{i}\n"
    for i in range(18)
)
pressure = pressure.replace("  call void", loads + "  call void").replace(
    "  ret i32 %z", ops + "  ret i32 %t17"
)
Path("test.ll").write_text(leaf + small + call + pressure)
for mode, attr in [("Os", "optsize"), ("Oz", "optsize minsize")]:
    Path(mode + ".ll").write_text(
        Path("test.ll")
        .read_text()
        .replace('nounwind "zeroize', f'nounwind {attr} "zeroize')
    )
