"""Run from the repository root with python tests/incremental/fingerprints.py <odin>."""

import subprocess
import sys
import tempfile
from pathlib import Path


def build(odin, root, *flags, expect_miss=False):
    args = [odin, "build", root, "-build-mode:obj", f"-out:{root}/objects",
            f"-internal-verify-fingerprints:{root}/verify", *flags]
    p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if expect_miss:
        if p.returncode == 0 or "1 missed" not in p.stdout:
            raise AssertionError(p.stdout)
    elif p.returncode or "0 missed" not in p.stdout:
        raise AssertionError(p.stdout)
    return p.stdout


def check_edit(odin, library, expr, before, after, result="int", body_only=False):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / "lib").mkdir()
        (root / "objects").mkdir()
        main = f'package main\nimport "lib"\nresult: {result}\nmain :: proc() {{\n\tresult = {expr}\n}}\n'
        (root / "main.odin").write_text(main)
        src = root / "lib" / "lib.odin"
        src.write_text("package lib\n" + library + "\n")
        build(odin, root, "-thread-count:1")
        verify = root / "verify"
        caller = verify / "fp-main.obj"
        original = caller.read_bytes()
        if body_only:
            repeat = build(odin, root, "-thread-count:8", "-internal-shuffle-global-entities:1879")
            if "0 changed, 0 new, 0 unnecessary" not in repeat:
                raise AssertionError(repeat)

        src.write_text("package lib\n" + library.replace(before, after) + "\n")
        msg = build(odin, root, "-thread-count:4")
        if body_only:
            if "1 changed, 0 new, 0 unnecessary" not in msg or caller.read_bytes() != original:
                raise AssertionError(msg)
            # Simulate an undetected change and check both sides survive the failure.
            broken = original[:-1] + bytes([original[-1] ^ 1])
            caller.write_bytes(broken)
            build(odin, root, "-thread-count:4", expect_miss=True)
            if caller.read_bytes() != broken or (verify / "fp-main.actual.obj").read_bytes() != original:
                raise AssertionError("lost the baseline or the fresh object")
            for suffix in ("ll", "tsv"):
                if not (verify / f"fp-main.actual.{suffix}").stat().st_size:
                    raise AssertionError("missing diagnostic output")
        elif caller.read_bytes() == original:
            raise AssertionError(f"{expr} did not exercise a caller change\n{msg}")
        print(expr, msg.strip())


def main(odin):
    call = "answer :: proc(v: int = 1) -> int {return v + 2}"
    check_edit(odin, call, "lib.answer()", "+ 2", "+ 3", body_only=True)
    check_edit(odin, call, "lib.answer()", "= 1", "= 5")

    values = "N :: 12\nA :: [2]int{N, 3}\nB :: A"
    check_edit(odin, values, "lib.A", "12", "13", "[2]int")
    check_edit(odin, values, "lib.B", "12", "13", "[2]int")
    check_edit(odin, values + "\nget :: proc(x: [2]int = A) -> int {return x[0]}",
               "lib.get()", "12", "13")

    poly = """Box :: struct($T: typeid) {v: T}
apply :: proc(x: Box($T), $n: int) -> int {return int(x.v) + n}
N :: 42"""
    expr = "lib.apply(lib.Box(int){v = 3}, lib.N)"
    check_edit(odin, poly, expr, "42", "43")
    check_edit(odin, poly, expr, "v: T", "v: T, b: int")

    check_edit(odin, "Inner :: struct {v: u32}\nOuter :: struct {inner: Inner}",
               "int(type_info_of(lib.Outer).size)", "v: u32", "v: [5]u32")

    # A write two calls away can prevent elimination of a defensive copy.
    check_edit(odin, """Big :: struct {a, b, c, d: int}
state: Big
get :: proc() -> int {
	return 1
}
read :: #force_no_inline proc(x: Big) -> int {return x.a + get()}""",
               "lib.read(lib.state)", "return 1", "state.a += 1\n\treturn 1")


if __name__ == "__main__":
    main(sys.argv[1])
