"""Inlining, runtime checks and dependencies of imported procedure bodies."""

import json
import os
import subprocess
from pathlib import Path

from object_build import build, compare, edit, source_files


def check_inlining(odin, root):
    main, lib = source_files(root)
    main.write_text("""package main
import "lib"
result: int
main :: proc() {result = lib.local(2) + lib.add(1)}
""")
    for param in ("int", "$T"):
        # Keep all token positions from 'proc' onwards fixed. The local call
        # exercises inlining. The external call inherits the same directive.
        for i, directive in enumerate(("#force_no_inline", "#force_inline", "", "#force_no_inline")):
            lib.write_text(f"""package lib
add :: {directive:16} proc(v: {param}) -> int {{return int(v) + 3}}
local :: proc(v: int) -> int {{return add(v)}}
""")
            compare(odin, root, "-o:speed", generated=None if i == 0 else 2)


def check_forced_imports(odin, root):
    main, lib = source_files(root)
    leaf = root / "src/leaf/leaf.odin"
    main.write_text("""package main
import "lib"
result: int
main :: proc() {result = lib.inc(41)}
""")
    lib.write_text("""package lib
import "../leaf"
inc :: #force_inline proc(x: $T) -> T {return #force_inline leaf.add(x)}
""")
    source = "package leaf\nadd :: proc(x: $T) -> T {return x + 1}\n"
    for flags in (("-o:speed",), ("-o:size", "-debug")):
        # The leaf is forced at the call site, the intermediate at its definition.
        first = edit(odin, root, leaf, source, *flags)
        compare(odin, root, *flags, generated=0)
        changed = edit(odin, root, leaf, source.replace("+ 1", "+ 2"), *flags, generated=3)
        assert first["main.obj"] != changed["main.obj"]

        # Adding or removing a static changes import eligibility alone.
        static = source.replace("return x + 1", "@(static) n: int = 3; return x + T(n)")
        for text, generated in [(static, 3), (static.replace("= 3", "= 4"), 1), (source, 3)]:
            restored = edit(odin, root, leaf, text, *flags, generated=generated)
        assert restored == first

    # A direct call must still import the body after taking its address.
    # An ordinary call to a different procedure only depends on its interface.
    main.write_text("""package main
import "lib"
saved: proc(x: int) -> int
result: int
main :: proc() {
    saved = lib.add
    result = lib.add(1) + lib.other(2)
}
""")
    source = """package lib
add :: #force_inline proc(x: int) -> int {return x + 3}
other :: proc(x: int) -> int {return x + 4}
"""
    first = edit(odin, root, lib, source, "-o:speed")
    other = source.replace("+ 4", "+ 5")
    edit(odin, root, lib, other, "-o:speed", generated=1)
    changed = edit(odin, root, lib, other.replace("+ 3", "+ 6"), "-o:speed", generated=2)
    assert first["main.obj"] != changed["main.obj"]


def check_selective_imports(odin, root):
    main, lib = source_files(root)
    leaf = root / "src/leaf/leaf.odin"
    source = """package main
import "lib"
result: int
main :: proc() {
    for i in 0..<10 {
        switch i {
        case 3: result += lib.step(i)
        case:   result += int(lib.step(i32(i)))
        }
    }
}
"""
    main.write_text(source)
    step = """package lib
import "../leaf"
step :: proc(x: $T) -> T {return leaf.add(x) + 1}
"""
    add = "package leaf\nadd :: proc(x: $T) -> T {return x + 2}\n"
    for flags in (("-o:speed",), ("-o:size", "-debug")):
        lib.write_text(step)
        first = edit(odin, root, leaf, add, *flags)
        compare(odin, root, *flags, generated=0)
        changed = edit(odin, root, leaf, add.replace("+ 2", "+ 3"), *flags)
        assert changed["main.obj"] != first["main.obj"]
        assert edit(odin, root, leaf, add, *flags) == first

        # The signature stays fixed when a body crosses the import limit.
        large = step.replace("return leaf.add(x)", "y := x; " + "y += 1; " * 64 + "return leaf.add(y)")
        rejected = edit(odin, root, lib, large, *flags)
        assert rejected["main.obj"] != first["main.obj"]
        edit(odin, root, lib, large.replace("+ 1}", "+ 2}"), *flags, generated=1)
        assert edit(odin, root, lib, step, *flags) == first

    # Ordinary loop calls can import larger bodies than specializations.
    ordinary = step.replace("x: $T) -> T", "x: int) -> int")
    caller = source.replace("int(lib.step(i32(i)))", "lib.step(i)")
    main.write_text(caller)
    first = edit(odin, root, lib, ordinary, "-o:speed")
    changed = edit(odin, root, lib, ordinary.replace("+ 1", "+ 2"), "-o:speed", generated=2)
    assert changed["main.obj"] != first["main.obj"]

    for declaration, call in (("step :: #force_no_inline proc", "lib.step("),
                              ("@(cold)\nstep :: proc", "lib.step("),
                              ("step :: proc", "#force_no_inline lib.step(")):
        main.write_text(caller.replace("lib.step(", call))
        text = ordinary.replace("step :: proc", declaration)
        edit(odin, root, lib, text, "-o:speed")
        edit(odin, root, lib, text.replace("+ 1", "+ 2"), "-o:speed", generated=1)


def check_loop_import_limits(odin, root):
    main, lib = source_files(root)
    loop = """package main
import "lib"
result: int
main :: proc() {
    for i in 0..<10 {result += lib.step(i)}
"""
    call = "    result += lib.step(result)\n"

    # Vary the weight without changing the signature.
    def body(n):
        return "package lib\nstep :: proc(x: int) -> int {\n    y := x\n" + "    y += 1\n" * n + "    return y + 1\n}\n"

    small, medium, large = body(0), body(24), body(64)
    for opt in ("-o:speed", "-o:size"):
        # Calls after the loop count too. A rejected body can shrink into the
        # next weight category without any changes in the calling module.
        for calls, accepted, rejected in ((2, medium, large), (3, small, medium)):
            main.write_text(loop + call * (calls - 1) + "}\n")
            first = edit(odin, root, lib, accepted, opt)
            blocked = edit(odin, root, lib, rejected, opt, generated=2)
            assert blocked["main.obj"] != first["main.obj"]
            edit(odin, root, lib, rejected.replace("y + 1", "y + 2"), opt, generated=1)
            assert edit(odin, root, lib, accepted, opt, generated=2) == first

        # One loop call is enough for a large body. A later forced call
        # must still import it even when the module exceeds the limit.
        forced = call.replace("lib.step", "#force_inline lib.step")
        # Taking the callee's address as an argument still counts as one direct call.
        address = loop.replace("lib.step(i)", "lib.step(i, rawptr(lib.step))")
        for caller, body_text in [
            (loop, large),
            (loop + call + forced, large),
            (address, large.replace("x: int", "x: int, f: rawptr")),
        ]:
            main.write_text(caller + "}\n")
            first = edit(odin, root, lib, body_text, opt)
            changed = edit(odin, root, lib, body_text.replace("y + 1", "y + 2"), opt, generated=2)
            assert changed["main.obj"] != first["main.obj"]


def check_runtime_checks(odin, root):
    source = """package main
import "base:runtime"
import "core:fmt"
import "core:os"

failure :: proc(prefix, message: string, loc: runtime.Source_Code_Location) -> ! {
    fmt.println(prefix, message, loc.line)
    os.exit(1)
}

main :: proc() {
    context.assertion_failure_proc = failure
    i := len(os.args)
    data: [2]int
    m: matrix[2, 2]f32
    switch os.args[1] {
    case "index": data[i] = 1
    case "negative": data[-i] = 1
    case "matrix": m[0, i] = 1
    case "slice": _ = data[:i+1]
    case "range": _ = data[i:1]
    case "multi": _ = raw_data(data[:])[i:1]
    case "tail": #unroll(3, tail=.None) for j in 0..<i {data[j] = j}
    case "assert": assert(i == 1)
    case "ensure": ensure(i == 1)
    case "assertf": fmt.assertf(i == 1, "i=%d", i)
    case "ensuref": fmt.ensuref(i == 1, "i=%d", i)
    case "pass":
        assert_contextless(i == 2)
        ensure_contextless(i == 2)
        _ = data[i:i]
        data[i-1] = 1
    }
}
"""
    (root / "src/main.odin").write_text(source)
    cases = {
        "index": "Bounds check failed 2 is out of range 0..<2",
        "negative": "Bounds check failed -2 is out of range 0..<2",
        "matrix": "Invalid matrix indices [0, 2] is out of range [0..<2, 0..<2]",
        "slice": "Invalid slice indices 0:3 is out of range 0..<2",
        "range": "Invalid slice indices 2:1 is out of range 0..<2",
        "multi": "Invalid slice indices 2:1",
        "tail": "Unroll tail check failed #unroll(3, tail=.None): 2 left over after the last group",
        "assert": "runtime assertion i == 1",
        "ensure": "unsatisfied ensure i == 1",
        "assertf": "runtime assertion i=2",
        "ensuref": "unsatisfied ensure i=2",
        "pass": "",
    }
    exe = root / "checks.exe"
    for flags in (("-o:speed",), ("-o:size", "-disable-assert", "-no-bounds-check")):
        subprocess.run([odin, "build", root / "src", *flags, f"-out:{exe}",
                        f"-incremental:{root / 'checks'}"], check=True)
        for case, message in cases.items():
            if "-no-bounds-check" in flags and case not in ("assert", "assertf", "ensure", "ensuref", "pass"):
                continue
            if "-disable-assert" in flags and case.startswith("assert"):
                message = ""
            line = next(n for n, s in enumerate(source.splitlines(), 1) if f'case "{case}"' in s)
            result = subprocess.run([exe, case], capture_output=True, text=True, timeout=10)
            assert result.returncode == (1 if message else 0), (case, result)
            assert result.stdout.strip() == (f"{message} {line}" if message else ""), (case, result)

    # Only lib.get's bounds check is reached by the read-only analysis.
    # The check between copying a and calling lib.get is a distinct import.
    (root / "src/lib/lib.odin").write_text("""package lib
get :: #force_no_inline proc(a: [8]int, i: int) -> int {return a[i]}
""")
    (root / "src/main.odin").write_text("""package main
import "lib"
saved: ^[8]int
index: int
result: int
main :: proc() {
    a: [8]int
    saved = &a
    defer saved = nil
    assert(index >= 0)
    result = lib.get(a, a[index])
}
""")
    odin_root = Path(os.environ.get("ODIN_ROOT", Path(odin).resolve().parent))
    overlay = root / "checks.json"
    errors = root / "error_checks.odin"
    builtins = root / "core_builtin.odin"
    overlay.write_text(json.dumps({"Replace": {
        (odin_root / "base/runtime" / p.name).as_posix(): p.as_posix() for p in (errors, builtins)
    }}))
    original = (odin_root / "base/runtime/error_checks.odin").read_bytes()
    checks = (odin_root / "base/runtime/core_builtin.odin").read_bytes()
    errors.write_bytes(original)
    builtins.write_bytes(checks)
    for flags in (("-o:speed",), ("-o:size", "-debug")):
        options = (*flags, f"-overlay:{overlay}")
        first = compare(odin, root, *options)
        handler = original.replace(b"Bounds check failed", b"Bounds check FAILED")
        errors.write_bytes(handler)
        cold = compare(odin, root, *options, generated=1)
        assert cold != first
        if "-debug" not in flags:
            assert cold["main.obj"] == first["main.obj"]
        errors.write_bytes(handler.replace(b"uint(index) < uint(count)", b"uint(index) > uint(count)"))
        hot = compare(odin, root, *options)
        for name in ("main.obj", "lib.obj"):
            assert hot[name] != cold[name]
        builtins.write_bytes(checks.replace(b'"runtime assertion"', b'"RUNTIME assertion"'))
        changed = compare(odin, root, *options)
        assert changed["main.obj"] != hot["main.obj"]
        errors.write_bytes(original)
        builtins.write_bytes(checks)
        assert compare(odin, root, *options) == first


def check_literal_dependencies(odin, root):
    src = root / "src"
    lib = src / "lib/lib.odin"
    lib.write_text("""package lib
apply :: #force_no_inline proc(x: $T, $f: proc(v: T) -> T) -> T {return f(x)}
""")
    main = src / "main.odin"
    source = """package main
import "lib"

plain :: proc(x: int) -> int {
    offset :: 3
    distance :: #force_no_inline proc(v: int) -> int {return v + 7}
    return lib.apply(x, proc(v: int) -> int {return distance(v) + offset})
}

outer :: proc(x: $T, $K: int) -> T {
    distance :: #force_no_inline proc(v: T, $n: int) -> T {return v + T(K+n)}
    return lib.apply(x, proc(v: T) -> T {return distance(v, 1) + distance(v, 2)})
}

main :: proc() {
    assert(plain(2) == 12)
    assert(outer(i32(4), 3) == 17)
    assert(outer(i64(5), 4) == 21)
}
"""
    main.write_text(source)
    # One thread can lower lib before main, even without parallel workers.
    for threads in (1, 32):
        build(odin, root, "full", "-o:speed", f"-thread-count:{threads}")

    first = compare(odin, root, "-o:speed")
    compare(odin, root, "-o:speed", generated=0)
    # Only the enclosing constant changes. The literal copied into lib must
    # see its new value even though its own source is unchanged.
    updated = source.replace("offset :: 3", "offset :: 4")
    changed = edit(odin, root, main, updated, "-o:speed")
    assert first["lib.obj"] != changed["lib.obj"]

    # Rebuild each side while the other module is cached.
    owner = edit(odin, root, main, updated.replace("v + 7", "v + 6"), "-o:speed", generated=1)
    assert owner["lib.obj"] == changed["lib.obj"]
    original = lib.read_text()
    lib.write_text(original.replace("return f(x)", "return f(x) + 1"))
    caller = compare(odin, root, "-o:speed", generated=1)
    assert caller["lib.obj"] != owner["lib.obj"]
    lib.write_text(original)

    # Force multiple partitions with identical helper types in distinct parents.
    calls = "\n".join(f"    assert(outer(i32(4), {i}) == {11+2*i})" for i in range(55))
    objects = edit(odin, root, main, source.replace("    assert(plain(2) == 12)", calls), "-o:speed")
    assert sum(name.startswith("main-") for name in objects) > 1

    # A helper declared inside a copied literal must still have one definition.
    main.write_text(source.replace("return distance(v) + offset", """
        helper :: proc(x: int) -> int {return distance(x)}
        return helper(v) + offset
    """))
    exe = root / "literal.exe"
    for flag in ("-use-separate-modules", f"-incremental:{root}/literal-cache"):
        subprocess.run([odin, "build", src, "-o:speed", flag, f"-out:{exe}"], check=True)
        subprocess.run([exe], check=True)
