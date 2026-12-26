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


def check_debug_inputs(odin):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / "objects").mkdir()
        for pkg in ("clock", "stable"):
            (root / pkg).mkdir()
        (root / "clock" / "clock.odin").write_text("""package clock
Stamp :: ODIN_COMPILE_TIMESTAMP
Next :: Stamp + 1
Positive :: Next > 0
offset :: proc() -> i64 {return 1}
""")
        (root / "stable" / "stable.odin").write_text("""package stable
import "../clock"
answer :: proc() -> int {
    when clock.Positive {
        return 1
    } else {
        return 2
    }
}
""")
        main = root / "main.odin"
        main.write_text("""package main
import "clock"
import "stable"
result: i64
main :: proc() {
    result = clock.Next + i64(stable.answer()) + clock.offset()
}
""")
        verify = root / "verify"

        def snapshot():
            msg = build(odin, root, "-debug", "-thread-count:4")
            print(msg.strip())
            return {p.stem: p.read_bytes().splitlines()[0] for p in verify.glob("*.tsv")}

        first = snapshot()
        second = snapshot()
        changed = {k for k in first if first[k] != second[k]}
        if changed != {"fp-builtin", "fp-clock", "fp-main"}:
            raise AssertionError(changed)

        main.write_text(main.read_text().replace("clock.Next +", "clock.Next -"))
        third = snapshot()
        if {k for k in second if second[k] != third[k]} != changed:
            raise AssertionError("an entry point edit invalidated unrelated debug data")


def check_defines(odin):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / "objects").mkdir()
        (root / "lib").mkdir()
        (root / "lib" / "lib.odin").write_text("""package lib
N :: #config(SIZE, 1)
Twice :: 2 * N
answer :: proc() -> int {
    when #config(FLIP, false) {
        return -Twice
    }
    return Twice
}
""")
        (root / "main.odin").write_text("""package main
import "lib"
result: int
main :: proc() {
    result = lib.answer() + lib.Twice
}
""")
        build(odin, root)
        for flags, count in [
            (["-define:SIZE=1"], 0),
            (["-define:SIZE=2"], 2),
            (["-define:SIZE=2", "-define:FLIP=true"], 1),
            (["-define:FLIP=true", "-define:SIZE=2"], 0),
            ([], 2),
        ]:
            msg = build(odin, root, *flags)
            if f"verified, {count} changed, 0 new, 0 unnecessary" not in msg:
                raise AssertionError(msg)

        (root / "main.odin").write_text("""package main
when #config(ALT, false) {
    answer :: proc() -> int {return 1}
} else {
    answer :: proc() -> int {return 2}
}
result: int
main :: proc() {result = answer()}
""")
        build(odin, root)
        for flags in (["-define:ALT=true"], []):
            msg = build(odin, root, *flags)
            if "verified, 1 changed, 0 new, 0 unnecessary" not in msg:
                raise AssertionError(msg)


def main(odin):
    check_debug_inputs(odin)
    check_defines(odin)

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

    # Moving an anonymous field leaves its identity intact. Reordering fields changes the access.
    record = """echo :: proc(v: $T) -> T {return v}
first :: proc() -> struct {value, other: int} {return {1, 2}}"""
    expr = "lib.echo(lib.first()).value"
    check_edit(odin, record, expr, "{value, other: int} {return {1, 2}}",
               "{ value, other: int} {return {3, 2}}", body_only=True)
    check_edit(odin, record, expr, "value, other", "other, value")

    check_edit(odin, "Inner :: struct {v: u32}\nOuter :: struct {inner: Inner}",
               "int(type_info_of(lib.Outer).size)", "v: u32", "v: [5]u32")

    # A body edit two calls away only matters if it changes copy elimination.
    library = """Big :: struct {a, b, c, d: int}
state: Big
get :: proc() -> int {
	return 1
}
read :: #force_no_inline proc(x: Big) -> int {return x.a + get()}"""
    check_edit(odin, library, "lib.read(lib.state)", "return 1", "return 2", body_only=True)
    check_edit(odin, library, "lib.read(lib.state)", "return 1", "state.a += 1\n\treturn 1")

    # The two calls trade read-only status. Counting dropped copies would miss this.
    check_edit(odin, """Big :: struct {a, b, c, d: int}
state: Big
Flip :: true
left :: #force_no_inline proc(x: Big) -> int {
	when Flip {state.a += 1}
	return x.a
}
right :: #force_no_inline proc(x: Big) -> int {
	when !Flip {state.a += 1}
	return x.b
}""", "lib.left(lib.state) + lib.right(lib.state)", "true", "false")


if __name__ == "__main__":
    main(sys.argv[1])
