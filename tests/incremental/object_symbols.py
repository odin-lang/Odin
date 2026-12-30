"""Declaration identity, polymorphic specializations and source positions."""

import re
import subprocess
import sys

from object_build import (
    DEBUG_MODES, build, changed_objects, check_reuse, compiler_output,
    edit, source_files, temporary_root, verified_profile,
)


def check_private_procedures(odin, root):
    src = root / "src"
    main = src / "main.odin"
    main.write_text("""package main
total: int
main :: proc() {total = left() + right()}
""")
    # Both files declare the same private generic. Its nested procedures have
    # identical names and signatures in sibling scopes.
    source = """package main
@(private="file")
pick :: proc(x: $T) -> T {
    v := x
    {
        step :: proc(n: T) -> T {return n + 1}
        v = step(v)
    }
    {
        step :: proc(n: T) -> T {return n + 2}
        v = step(v)
    }
    return v
}
@(private="package")
SIDE :: proc() -> int {return int(pick(i32(1))) + int(pick(i64(2)))}
"""
    left, right = src / "left.odin", src / "right.odin"
    right.write_text(source.replace("SIDE", "right"))

    def profile(text, *flags):
        left.write_text(text.replace("SIDE", "left"))
        _, bodies, _, _ = verified_profile(odin, root, *flags)
        return {name: fields[:4] for name, fields in bodies.items() if name.startswith("main::")}

    shifted = source.replace("package main", "package main\n")
    for flags in DEBUG_MODES:
        before = profile(source, *flags)
        # Two files, two specializations, each with its own pair of nested procedures.
        assert len({v[1] for name, v in before.items() if "::pick:" in name}) == 2*2*3
        assert before == profile(shifted, *flags)

    # A file tag can change visibility without touching the declaration itself.
    tagged = source.replace('@(private="file")', '').replace("pick", "choose")
    private_file = profile("#+private file\n" + tagged, "-debug")
    private_pkg = profile("#+private package\n" + tagged, "-debug")
    for name, fields in private_file.items():
        if "::choose:" in name:
            assert fields[1] != private_pkg[name][1], name

    # The same set of dependencies bound to opposite call sites must change the caller.
    main.write_text("""package main
total: int
main :: proc() {total = first() - second()}
""")
    aliases = "first :: left; second :: right"
    direct = profile(source + aliases)
    swapped = profile(source + "first :: right; second :: left")
    assert direct["main::main"][3] != swapped["main::main"][3]

    # The caller explicitly observes the declaration line even without debug information.
    main.write_text("""package main
total: int
main :: proc() {total = left() + int(#location(left).line)}
""")
    direct = profile(source)
    moved = profile(shifted)
    assert direct["main::main"][3] != moved["main::main"][3]

    left.unlink()
    right.unlink()


def check_runtime_locations(odin, root):
    main, lib = source_files(root)
    main.write_text("""package main
import "lib"
total: int
main :: proc() {total = lib.test(int(4)) + lib.test(i32(7))}
""")

    def profile(text, flags):
        lib.write_text(text)
        decls, bodies, obj, log = verified_profile(odin, root, *flags)
        tests = {k: v for k, v in decls.items() if k.startswith("lib::test:")}
        assert len(tests) == 2
        inputs = {name: [edge for edge in bodies[name][6:] if edge.startswith("E")] for name in tests}
        return tests, inputs, obj, log

    for flags in DEBUG_MODES:
        for body, runtime in [
            ("v := int(x); return v + 1", False),
            ("A :: [2]int{3, 4}; done: for {break done}; return A[0] + int(x)", False),
            ("a := [8]int{}; return a[x]", True),
            ("return int(#location().line)", True),
            ("return caller_line()", True),
        ]:
            text = "package lib\ncaller_line :: proc(loc := #caller_location) -> int {return int(loc.line)}\n"
            text += "test :: proc(x: $T) -> int {" + body + "}\n"
            before, inputs, old, _ = profile(text, flags)
            after, moved_inputs, new, log = profile(text.replace("test ::", "\ntest ::"), flags)
            assert before == after, (body, flags, before, after)
            if runtime or flags:
                assert inputs != moved_inputs and old != new, (body, flags)
            else:
                assert inputs == moved_inputs, (body, flags)
                check_reuse(log)
            assert old["main.obj"] == new["main.obj"]

    # Both callers infer the same N. A fresh signature probe and a lookup
    # hit must agree even if a different thread creates the specialization.
    matrices = """package lib
square :: proc(a: $M/matrix[$N, N]$E) -> M {return a * a}
apply :: proc{square}
test :: proc(x: $T) -> int {
    a: matrix[4, 4]f64
    return int(apply(apply(a))[0, 0]) + int(x)
}
"""
    profile(matrices, ())
    for threads in (1, 8):
        _, log = build(odin, root, "cache", f"-thread-count:{threads}")
        check_reuse(log)

    # Reusing a module must preserve its dependencies for the next edit.
    # Move only the pure procedure first, then the location-consuming one.
    main.write_text("""package main
import "lib"
total: int
main :: proc() {total = lib.line() + lib.pure()}
""")
    text = """package lib
line :: proc() -> int {return int(#location().column)}
pure :: proc() -> int {return 42}
"""
    lib.write_text(text)
    build(odin, root, "cache")
    text = text.replace("pure ::", "\npure ::")
    lib.write_text(text)
    _, log = build(odin, root, "cache")
    check_reuse(log)
    edit(odin, root, lib, text.replace("line ::", "  line ::"), generated=1)

    # A folded #line affects the value even if no runtime location was emitted.
    lib.write_text(text.replace("int(#location().column)", "#line"))
    build(odin, root, "cache")
    edit(odin, root, lib, "\n" + lib.read_text(), generated=1)


def check_default_arguments(odin, root):
    main, lib = source_files(root)
    main.write_text("""package main
import "lib"
total: int
main :: proc() {total = lib.pick(i32(4), 5) + lib.pick(i64(6), 7)}
""")
    source = """package lib
pick :: proc(x: $T, y: int, flag := true, n: T = 2, p: ^int = nil,
             a := [2][2]int{{3, 4}, {5, 6}}, loc := #caller_location,
             text := #caller_expression(x)) -> int {
    return int(x+n) + y + int(flag) + int(p == nil) + a[0][0] + int(loc.line) + len(text)
}
"""

    def profile(text, *flags):
        lib.write_text(text)
        decls, _, full, _ = verified_profile(odin, root, *flags)
        interfaces = {name: v[1] for name, v in decls.items() if name.startswith("lib::pick:")}
        assert len(interfaces) == 2
        return interfaces, decls["main::main"][3], full["main.obj"]

    for flags in DEBUG_MODES:
        before = profile(source, *flags)
        shifted = source.replace("pick ::", "\npick ::").replace("flag :=", "   flag :=")
        assert before == profile(shifted, *flags)

        for old, new in [("true", "false"), ("T = 2", "T = 9"), ("{3, 4}", "{8, 4}"),
                         ("#caller_expression(x)", "#caller_expression(y)")]:
            changed = profile(source.replace(old, new), *flags)
            assert all(a != b for a, b in zip(before, changed)), (old, flags)

        # A folded #line observes the default's own position, unlike #caller_location.
        line = source.replace("T = 2", "T = #line")
        direct = profile(line, *flags)
        moved = profile(line.replace("pick ::", "\npick ::"), *flags)
        assert all(a != b for a, b in zip(direct, moved))

        # LLVM evaluates this expression in the caller. Move only the target
        # of #location, with and without a deferred default bypassing lookup.
        runtime = """package lib
import "base:runtime"
Info :: struct {loc: runtime.Source_Code_Location}
pick :: proc(x: $T, y: int, n: T = 2, meta := &Info{#location(target)}) -> int {
    return int(meta.loc.line)
}
target :: proc() {}
"""
        for text in (runtime, runtime.replace("n: T = 2, ", "")):
            direct = profile(text, *flags)
            moved = profile(text.replace("target ::", "\ntarget ::"), *flags)
            assert direct[1] != moved[1] and direct[2] != moved[2]


def check_literal_names(odin):
    if sys.platform != "win32":
        return

    # Exercise both the sparse aggregate copy and the later FastISel store.
    body = """
    a := intrinsics.constant_utf16_cstring("A")
    b := [48]byte{0=9}
    c := Big{data={0=1}}
    loc := #location()
    s := "kept"
    w := string16("wide")
    d := #load("data.txt")
    return int(a[i]) + int(b[i]) + int(c.data[i]) + int(s[i]) + int(w[i]) + int(d[i]) + int(loc.line)
"""
    source = """package main
import "base:intrinsics"
Big :: struct {data: [80]byte, pad: [256]byte}
first :: #force_no_inline proc(i: int) -> int {FIRST}
second :: #force_no_inline proc(i: int) -> int {
""" + body + """
}
result: int
site :: #force_no_inline proc(v: $T) -> int {
    a := #location()
    b := #location()
    return int(a.line + b.line) + int(v)
}
main :: proc() {result = first(0) + second(0) + site(i32(1)) + site(i64(2))}
"""
    with temporary_root() as root:
        main = root / "main.odin"
        (root / "data.txt").write_bytes(b"asset")

        def definitions(text):
            main.write_text(text)
            subprocess.run([odin, "build", main, "-file", "-use-single-module", "-o:none",
                            "-keep-temp-files", f"-out:{root / 'main.exe'}"], check=True)
            ir = (root / "main.ll").read_bytes()
            # Both specializations reference the same two distinct source locations.
            bodies = re.findall(rb'^define [^\n]*::site:[^\n]*\n(.*?)^}', ir, re.M | re.S)
            sites = [set(re.findall(rb'@"(scl\$[^"]+)"', body)) for body in bodies]
            assert len(sites) == 2 and sites[0] == sites[1] and len(sites[0]) == 2, sites
            literals = {line for line in ir.splitlines() if line.startswith(b'@"csbs$') or
                        (line.startswith((b'@"ccpy', b'@"csbw$')) and b"::second$" in line)}
            return literals, sites[0]

        original = source.replace("FIRST", "return i")
        before, sites = definitions(original)
        assert all(any(line.startswith(prefix) for line in before)
                   for prefix in (b'@"ccpy$', b'@"ccpy.fast$', b'@"csbw$', b'@"csbs$8$', b'@"csbs$16$'))
        earlier = body.replace('"kept"', '"earlier"').replace('"wide"', '"new"')
        after, moved = definitions(source.replace("FIRST", earlier))
        assert before <= after, before - after
        assert sites.isdisjoint(moved)

        # Reserve one short name without moving either site. Both globals must
        # switch to exact names even if the collision occurs at the second site.
        assert all(re.fullmatch(rb'scl\$[0-9a-f]{32}', name) for name in sites)
        exact = []
        for name in sorted(sites):
            text = original.replace("result = first", "result = taken + first")
            text += f'@(link_name="{name.decode()}") taken: int\n'
            _, names = definitions(text)
            assert all(name.startswith(b"scl$exact$") for name in names), names
            exact.append(names)
        assert exact[0] == exact[1]


def link_and_run(odin, src, exe, cache, *flags, verify_threads, generated=None):
    """Run both builds in order. A verification build must check every generated object."""
    outputs = []
    for mode, threads in (("incremental", 8), ("verify-incremental", verify_threads)):
        args = [odin, "build", src, *flags, f"-out:{exe}", f"-thread-count:{threads}",
                f"-internal-shuffle-global-entities:{threads}", "-show-timings", f"-{mode}:{cache}"]
        log = compiler_output(args)
        counts = re.search(r"(\d+) generated, (\d+) verified", log)
        if mode == "verify-incremental":
            assert counts and counts[1] == counts[2], log
        elif generated is not None:
            assert counts and int(counts[1]) == generated, log
        outputs.append(subprocess.check_output([exe]))
    return outputs


def check_local_symbols(odin, root):
    main = root / "src/main.odin"
    source = """package main

import "core:fmt"

Fn :: proc() -> int
a := proc() -> int { return 10 }
b := proc() -> int { return 11 }
both := [2]Fn{proc() -> int { return 12 }, proc() -> int { return 13 }}

Box :: [1]Fn
boxed :: proc($box: Box) -> typeid {
    Marker :: struct {x: int}
    return typeid_of(Marker)
}

identity :: proc($f: Fn) -> typeid {
    Marker :: struct {x: int}
    return typeid_of(Marker)
}

defaulted :: proc($T: typeid, $N: int, f := proc() -> int { return N }) -> Fn {
    return f
}

collect :: proc($T: typeid, $N: int) -> [8]Fn {
    r: [8]Fn
    {
        inner :: proc($U: typeid, $K: int) -> int { return K + N }
        r[0] = proc() -> int { return inner(i32, 1) }
        r[1] = proc() -> int { return inner(i32, 2) }
    }
    {
        inner :: proc($U: typeid, $K: int) -> int { return K + N + 10 }
        r[2] = proc() -> int { return inner(i32, 1) }
    }
    r[3] = proc() -> int { return N }
    r[4] = proc() -> int { return N }
    r[5] = defaulted(T, N)
    outer := proc() -> Fn { return proc() -> int { return N + 1 } }
    r[6] = outer()
    r[7] = proc() -> int { return N + 2 }
    return r
}

main :: proc() {
    assert(a() == 10 && b() == 11 && both[0]() == 12 && both[1]() == 13)
    ids := [2]typeid{identity(proc() -> int {return 1}), identity(proc() -> int {return 1})}
    assert(ids[0] != ids[1])
    fmt.println(transmute(u64)ids[0], transmute(u64)ids[1])
    first := boxed(Box{proc() -> int {return 1}})
    second := boxed(Box{proc() -> int {return 1}})
    assert(first != second)
    fmt.println(transmute(u64)first, transmute(u64)second)
    groups := [3][8]Fn{collect(int, 1), collect(int, 2), collect(f32, 1)}
    assert(defaulted(int, 1) == groups[0][5])
    for g, i in groups {
        n := i%2 + 1
        values := [8]int{n+1, n+2, n+11, n, n, n, n+1, n+2}
        for f, j in g {
            assert(f() == values[j])
            for h, k in groups {
                for other, l in h {
                    assert((f == other) == (i == k && j == l))
                }
            }
        }
    }
}
"""
    main.write_text(source)
    # A byte shift alone must not rename local functions or their specializations.
    before, _ = build(odin, root, "full", "-thread-count:1")
    main.write_text("/*shift*/" + source)
    after, _ = build(odin, root, "full", "-thread-count:8", "-internal-shuffle-global-entities:591")
    assert before == after, changed_objects(before, after)

    exe = root / "literals.exe"
    cache = root / "literal-cache"
    expected = None
    for text in (source, "// shift\n" + source):
        main.write_text(text)
        # The type IDs stay put, but the named RTTI record must follow the new line.
        for ids in link_and_run(odin, main.parent, exe, cache, "-debug", verify_threads=4):
            if expected is None:
                expected = ids
            assert ids == expected, "procedure-valued parameters changed identity"


def check_shared_statics(odin, root):
    src = root / "src"
    lib = src / "lib/lib.odin"
    main = src / "main.odin"
    helper = src / "helper"
    helper.mkdir()
    source = """package lib
counter :: proc($T: typeid, f := proc(second: bool) -> ^int {
    if second {
        @(static) value: int
        return &value
    }
    {
        @(static) value: int
        return &value
    }
}) -> proc(bool) -> ^int {
    return f
}
"""
    (helper / "helper.odin").write_text("""package helper
import "../lib"
get :: proc() -> ^int {return lib.counter(int)(false)}
""")
    program = """package main
import "lib"
import "helper"
main :: proc() {
    a := lib.counter(int)(false)
    b := lib.counter(int)(true)
    c := lib.counter(f32)(false)
    assert(a != b && b != c && a != c)
    a^ = 42
    assert(helper.get() == a && helper.get()^ == 42)
}
"""
    cache = root / "static-cache"
    exe = root / "static.exe"
    # Both callers emit the default literal. Rebuild one while reusing the other.
    for flags in DEBUG_MODES:
        main.write_text(program)
        shifted = "/* shifted */" + source
        for text, caller, generated in [
            (source, None, None),
            (shifted, None, None if flags else 0),
            (shifted, program.replace("42", "43"), 1),
        ]:
            lib.write_text(text)
            if caller is not None:
                main.write_text(caller)
            link_and_run(odin, src, exe, cache, *flags, verify_threads=2, generated=generated)


def check_lexical_scopes(odin, root):
    # Same-named sibling procedures, nested inside type and constant specializations.
    main = root / "src/main.odin"
    source = """package main
import "core:fmt"

collect :: proc($T: typeid, $N: int) -> [6]typeid {
    result: [6]typeid
    Local :: struct {v: T}
    result[0] = typeid_of(Local)
    {
        Item :: struct {v: int}
        result[1] = typeid_of(Item)
        inner :: proc($U: typeid) -> typeid {
            deep :: proc() -> typeid {
                Value :: struct {v: int}
                return typeid_of(Value)
            }
            return deep()
        }
        result[2] = inner(i32)
        result[3] = inner(i64)
    }
    {
        Item :: struct {v: int}
        result[4] = typeid_of(Item)
        inner :: proc($U: typeid) -> typeid {
            deep :: proc() -> typeid {
                Value :: struct {v: int}
                return typeid_of(Value)
            }
            return deep()
        }
        result[5] = inner(i32)
    }
    return result
}

main :: proc() {
    all := [3][6]typeid{collect(int, 1), collect(int, 2), collect(f32, 1)}
    for ids in all {
        for id in ids {
            fmt.println(transmute(u64)id)
        }
    }
}
"""
    exe = root / "scopes.exe"

    def ids(text, *flags):
        main.write_text(text)
        subprocess.run([odin, "build", main.parent, f"-out:{exe}", *flags], check=True)
        return subprocess.check_output([exe]).split()

    expected = ids(source, "-thread-count:1")
    assert len(expected) == len(set(expected)) == 18, "local type identities collided"

    flags = ["-debug", "-thread-count:8", "-internal-shuffle-global-entities:1879",
             f"-incremental:{root / 'scope-cache'}"]
    moved = source.replace("collect ::", "unused :: proc() { if true {} }\ncollect ::")
    for text in (source, moved, moved.replace("Local ::", "   Local ::")):
        assert ids(text, *flags) == expected, "local type identities changed with source offsets or checking order"
