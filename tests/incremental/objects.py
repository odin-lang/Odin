"""Compare incremental objects with independent separate-module builds."""

import concurrent.futures
import hashlib
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
from pathlib import Path
from unittest.mock import patch


def build(odin, root, mode, *flags, corrupt=False, argv0=None, cache=None):
    if cache is None:
        cache = root / "cache"
    with tempfile.TemporaryDirectory(dir=root) as out:
        flag = {
            "full": "-use-separate-modules",
            "diagnostic": f"-internal-verify-fingerprints:{out}/verify",
            "cache": f"-incremental:{cache}",
            "verify": f"-verify-incremental:{cache}",
        }[mode]
        # Check the same key with the cache option last on reuse and first on verification.
        if mode == "cache" and "-show-debug-messages" not in flags:
            flags = (*flags, "-show-debug-messages")
        options = [*flags, flag] if mode == "cache" else [flag, *flags]
        args = [argv0 or odin, "build", root / "src", "-build-mode:obj", f"-out:{out}", *options]
        p = subprocess.run(args, executable=odin, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if corrupt:
            if p.returncode == 0 or "Corrupt object cache entry" not in p.stdout:
                raise AssertionError(p.stdout)
        elif p.returncode:
            raise AssertionError(p.stdout)
        objects = {f.name: f.read_bytes() for f in Path(out).glob("*.obj")}
        if not objects:
            raise AssertionError(p.stdout)
        if "-keep-temp-files" in flags and len(list(Path(out).glob("*.ll"))) != len(objects):
            raise AssertionError("expected IR for every object, including cache hits")
        return objects, p.stdout


def project_cache(root):
    manifest, = root.glob("*/manifest.odinc")
    return manifest.parent


def cached_main_object(root, objects):
    return next(p for p in project_cache(root / "cache").glob("object-main-*.obj")
                if p.read_bytes() == objects["main.obj"])


def check_reuse(log, patched=0):
    if not re.search(r"LLVM modules: \d+ skipped, 0 generated", log):
        raise AssertionError(log)
    match = re.search(r"CodeView checksums: (\d+) patched", log)
    if (int(match[1]) if match else 0) != patched:
        raise AssertionError(log)


def check_retry(log, count):
    assert log.count("[Section] Object Cache Lookup") == 2, log
    assert "LLVM modules: 0 skipped," in log, log
    assert f"Object cache: 0 reused, {count} generated," in log, log


def compare(odin, root, *flags, generated=None, retry=False):
    cached, msg = build(odin, root, "cache", "-thread-count:8", *flags)
    # Diagnostics force fresh emission with the same incremental module partition.
    full, _ = build(odin, root, "diagnostic", "-thread-count:1", *flags)
    verified, report = build(odin, root, "verify", "-thread-count:4",
                             "-internal-shuffle-global-entities:1879", *flags)
    if full != cached or full != verified:
        names = full.keys() | cached.keys() | verified.keys()
        raise AssertionError([k for k in names if not full.get(k) == cached.get(k) == verified.get(k)])
    match = re.search(r"Object cache: (\d+) reused, (\d+) generated", msg)
    if not match or sum(map(int, match.groups())) != len(full) or ", 0 IR changes," not in msg:
        raise AssertionError(msg)
    if retry:
        check_retry(msg, len(full))
    if generated == 0:
        check_reuse(msg)
    if generated is not None and int(match[2]) != generated:
        raise AssertionError(msg)
    if f"0 reused, {len(full)} generated, {len(full)} verified," not in report:
        raise AssertionError(report)
    print(match[0])
    # Every completed snapshot should own exactly its current objects.
    entries = project_cache(root / "cache").glob("object-*")
    assert sorted(p.read_bytes() for p in entries) == sorted(full.values())
    return full


def check_flags(odin, root, original):
    resource = root / "test.rc"
    resource.write_text("1 RCDATA { 42 }\n")
    flags = [
        ("-show-timings",), ("--show-more-timings",),
        ("-show-timings", "-export-timings:json", f"-export-timings-file:{root}/times.json"),
        ("-show-more-timings", "-export-timings:csv", f"-export-timings-file:{root}/times.csv"),
        ("-show-debug-messages",), ("-show-system-calls",), ("-show-import-graph",),
        ("-show-defineables",), (f"-export-defineables:{root}/defines.csv",),
        ("-export-dependencies:json", f"-export-dependencies-file:{root}/deps.json"),
        ("-export-dependencies:make", f"-export-dependencies-file:{root}/deps.mk"),
        (f"-export-linked-libs-file:{root}/libs.txt",),
        ("-terse-errors",), ("-verbose-errors",), ("-json-errors",),
        ("-max-error-count:5",), ("--did-you-mean-limit=2",),
        ("-ignore-warnings",), ("-warnings-as-errors",), ("-no-threaded-checker",),
        ("-extra-linker-flags:/NOLOGO",), ("-print-linker-flags",),
        (f"-pdb-name:{root}/test.pdb",), (f"-resource:{resource}",), (),
    ]
    for args in flags:
        cached, log = build(odin, root, "cache", *args)
        check_reuse(log)
        if f"Object cache: {len(original)} reused, 0 generated," not in log:
            raise AssertionError((args, log))
        full, _ = build(odin, root, "diagnostic", *args)
        if full != original or cached != full:
            raise AssertionError(("flag changed object bytes", args))

    # Keep the compiler invocation and flags that can affect generated code.
    for argv0, args in [
        ("other-odin", ()),
        (None, ("-error-pos-style:unix",)),
        (None, ("-no-bounds-check",)),
        (None, (f"-collection:one={root}", f"-collection:two={root}/src")),
        (None, (f"-sandbox-root:{root}/src", f"-sandbox-root:{root}/out")),
    ]:
        cached, log = build(odin, root, "cache", *args, argv0=argv0)
        full, _ = build(odin, root, "diagnostic", *args, argv0=argv0)
        if "Object cache: 0 reused," not in log or cached != full:
            raise AssertionError((argv0, args, log))
        compare(odin, root, generated=len(original))


def check_project_caches(odin, root, cache=None):
    out = root / "projects"
    out.mkdir(exist_ok=True)
    base = cache or out / ".odin-cache"
    foo, bar = out / "foo.odin", out / "bar.odin"
    for src in (foo, bar):
        src.write_text('package main\nimport "core:fmt"\nmain :: proc() {fmt.println(#config(VALUE, 0))}\n')

    def link(src, value, *flags, verify=False, concurrent_build=False):
        exe = out / f"{src.stem}.exe"
        if concurrent_build and cache:
            exe = out / str(value) / exe.name
            exe.parent.mkdir()
        mode = "-verify-incremental" if verify else "-incremental"
        args = [odin, "build", src, "-file", f"-out:{exe}", "-thread-count:2", f"-define:VALUE={value}",
                "-show-timings", *flags, f"{mode}:{cache}" if cache else mode]
        p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=90)
        if p.returncode:
            raise AssertionError(p.stdout)
        if not concurrent_build or cache:
            assert int(subprocess.check_output([exe], timeout=10)) == value
        return p.stdout

    link(foo, 1)
    first = project_cache(base)
    assert first.name.startswith("foo.odin-")
    lock = first / "cache.lock"
    assert lock.read_bytes() == b"\x00"
    link(bar, 2)
    second, = {p.parent for p in base.glob("*/manifest.odinc")} - {first}
    untouched = {p: p.read_bytes() for p in second.iterdir()}
    old = set(first.glob("object-*.obj"))
    link(foo, 3, "-debug")
    assert old - set(first.glob("object-*.obj"))
    check_reuse(link(foo, 3, "-debug"))
    link(foo, 3, "-debug", verify=True)

    # Simulate interruption after object publication but before cleanup.
    orphan = first / "object-unused-0123456789abcdef.obj"
    orphan.write_bytes(b"orphan")
    lock.write_bytes(b"\x01")
    check_reuse(link(foo, 3, "-debug"))
    assert not orphan.exists() and lock.read_bytes() == b"\x00"

    # With the default cache, contend for the exact same executable.
    # With a shared root, keep each output so we can run every variant.
    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
        jobs = [pool.submit(link, foo, i, "-debug", concurrent_build=True) for i in range(4, 12)]
        for job in jobs:
            report = job.result()
            assert re.search(r"Object cache: [1-9]\d* reused, [1-9]\d* generated", report), report
    if cache is None:
        last = int(subprocess.check_output([out / "foo.exe"], timeout=10))
        assert last in range(4, 12)
        check_reuse(link(foo, last, "-debug"))

    link(foo, 12, "-debug")
    report = link(foo, 12, "-debug", verify=True)
    check_reuse(link(foo, 12, "-debug"))
    count = len(list(first.glob("object-*.obj")))
    assert f"{count} generated, {count} verified," in report, (count, report)
    assert {p.parent for p in base.glob("*/manifest.odinc")} == {first, second}
    assert {p: p.read_bytes() for p in second.iterdir()} == untouched
    check_reuse(link(bar, 2))


def check_run(odin, root):
    src = root / "run.odin"
    src.write_text('package main\nimport "core:fmt"\nimport "core:os"\nmain :: proc() {fmt.println(os.args[1])}\n')
    exe = root / "run.exe"
    cache = root / "run cache"
    flags = ["-file", f"-out:{exe}", f"-incremental:{cache}"]

    # Arguments after -- belong to the program, even when they look like compiler flags.
    cold = subprocess.check_output([odin, "run", src, *flags, "--", "-incremental"], stderr=subprocess.STDOUT, text=True)
    assert cold.strip() == "-incremental" and not exe.exists(), cold
    project_cache(cache)
    warm = subprocess.check_output([odin, "run", *flags, "-show-timings", src, "--", "second argument"],
                                   stderr=subprocess.STDOUT, text=True)
    check_reuse(warm)
    assert "second argument" in warm.splitlines() and not exe.exists(), warm

    verify = [odin, "run", src, "-file", f"-out:{exe}", f"-verify-incremental:{cache}", "--", "third"]
    result = subprocess.run(verify, capture_output=True, text=True, check=True)
    assert result.stdout.strip() == "third" and not exe.exists(), result
    assert re.search(r"([1-9]\d*) generated, \1 verified,", result.stderr), result.stderr


def check_reset(odin, root):
    out = root / "out"
    out.mkdir()
    cache = out / ".odin-cache"
    obj = out / "main.obj"
    base = [odin, "build", root / "src", "-build-mode:obj", f"-out:{out}"]
    cached = [*base, "-incremental", "-show-timings"]

    def build_cached():
        return subprocess.check_output(cached, stderr=subprocess.STDOUT, text=True)

    build_cached()
    subprocess.run([*base, "-verify-incremental"], check=True)
    project_cache(cache)
    assert not (cache / "projects").exists()
    original = obj.read_bytes()

    # Clear both project snapshots and any whole-build entries left by older compilers.
    legacy = cache / "0123456789abcdef"
    legacy.mkdir()
    (legacy / "output").write_bytes(b"old output")
    (legacy / "outputs.manifest").write_bytes(b"6 output\n")
    (legacy / "args.manifest").write_bytes(b"args")

    def clear(*args, success=True):
        p = subprocess.run([odin, "clear-cache", *args], cwd=out, capture_output=True, text=True)
        assert (p.returncode == 0) == success, (args, p.stdout, p.stderr)

    for path in ("", f"-out:{obj}", f"--out={out}", obj):
        clear(path, success=False)
    clear(cache, out, success=False)
    clear(out)
    assert obj.read_bytes() == original
    check_reuse(build_cached())

    for args in [(), (cache,)]:
        clear(*args)
        clear(*args)
        assert not cache.exists()
        assert obj.read_bytes() == original

        cold = build_cached()
        assert "Object cache: 0 reused," in cold, cold
        check_reuse(build_cached())

    # A custom cache may share its directory with other projects and ordinary files.
    custom = out / "shared cache"
    subprocess.run([*base, f"-incremental:{custom}"], check=True)
    project = project_cache(custom)
    for name in (
        "object-stale-0123456789abcdef.o",
        "object-app-0123456789abcdef.obj.12.34.tmp",
        "manifest.odinc.12.34.tmp",
    ):
        (project / name).write_bytes(b"temp")
    generated = list(project.iterdir())

    other = custom / "other-0123456789abcdef"
    keep = [
        custom / "source.odin",
        custom / "object-abc-0123456789abcdef.obj",
        custom / "0123456789abcdef" / "output",
        other / "cache.lock",
        other / "manifest.odinc",
        other / "object-app-0123456789abcdef.o",
        project / "object-user.obj",
        project / "manifest.odinc.keep.tmp",
        project / "notes" / "data",
        project / "procedures.tsv",
    ]
    for file in keep:
        file.parent.mkdir(exist_ok=True)
        file.write_bytes(b"x")

    clear(custom.name)
    for file in keep:
        assert file.read_bytes() == b"x", file
    for file in generated:
        assert not file.exists(), file
    assert obj.read_bytes() == original
    check_reuse(build_cached())


def check_loads(odin, root):
    src = root / "src"
    data = src / "payload.bin"
    payload = bytes(range(256)) * 4096
    data.write_bytes(payload)
    (src / "lib" / "lib.odin").write_text("""package lib
Text :: #load("../payload.bin", string)
text :: proc() -> string {return Text}
""")
    main_file = src / "main.odin"
    main_file.write_text("""package main
import "lib"
Bytes :: #load("payload.bin")
Words :: #load("payload.bin", []u32)
main :: proc() {
	s := lib.text()
	b := Bytes
	w := Words
	assert(len(s) == len(b))
	assert(len(w) == len(b)/4)
	assert(s[7] == b[7])
	assert(w[0] == 0x03020100)
	assert(uintptr(raw_data(w)) % 16 == 0)
	c := cstring(lib.Text)
	assert(([^]u8)(c)[len(s)] == 0)
	assert(b[7] == 7)
}
""")

    first = compare(odin, root)
    loads = [name for name in first if "$load$" in name]
    if len(loads) != 1 or sum(obj.count(payload) for obj in first.values()) != 1:
        raise AssertionError("expected one shared payload")
    name = loads[0]
    if payload not in first[name]:
        raise AssertionError("payload was not split")
    compare(odin, root, generated=0)
    main_file.write_text(main_file.read_text().replace("b[7] == 7", "b[7] != 0"))
    second = compare(odin, root, generated=1)
    if second[name] != first[name] or second["main.obj"] == first["main.obj"]:
        raise AssertionError("source edit should leave the payload alone")
    changed = payload[:7] + b"\x09" + payload[8:]
    data.write_bytes(changed)
    third = compare(odin, root)
    if changed not in third[name] or payload in third[name]:
        raise AssertionError("stale data after same-size payload edit")
    # A load evaluated only at compile time must not put its bytes in the executable.
    main_file.write_text('package main\nN :: len(#load("payload.bin", string))\nresult: int\nmain :: proc() {result = N}\n')
    if any("$load$" in key for key in compare(odin, root)):
        raise AssertionError("unused payload emitted")

    main_file.write_text('package main\nvalue: []byte\nmain :: proc() {value = #load("payload.bin")}\n')
    data.write_bytes(payload[:-1])
    if any("$load$" in key for key in compare(odin, root)):
        raise AssertionError("small load should be inline")


def read_procedure_profile(path):
    decls, bodies = {}, {}
    for line in path.read_text(encoding="utf-8").splitlines():
        kind, *fields = line.split("\t")
        if kind == "D":
            *identity, name = fields
            assert name not in decls, name
            decls[name] = identity
        elif kind == "P":
            proc_id, interface, abi, body, lowered, _, count, name, *edges = fields
            assert name not in bodies, name
            bodies[name] = [proc_id, interface, abi, body, lowered, count, *edges]
    for name, identity in decls.items():
        assert identity == bodies[name][:4], name
    return decls, bodies


def verified_profile(odin, root, *flags):
    cached, log = build(odin, root, "cache", "-thread-count:8", *flags)
    full, _ = build(odin, root, "verify", "-internal-profile-procedures",
                    "-thread-count:1", "-internal-shuffle-global-entities:1879", *flags)
    assert cached == full
    # Only the full build has a body record for every declaration.
    decls, bodies = read_procedure_profile(project_cache(root / "cache") / "procedures.tsv")
    return decls, bodies, full, log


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
    for flags in [(), ("-debug",)]:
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
    src = root / "src"
    main = src / "main.odin"
    lib = src / "lib" / "lib.odin"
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

    for flags in [(), ("-debug",)]:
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
    lib.write_text(text.replace("line ::", "  line ::"))
    compare(odin, root, generated=1)

    # A folded #line affects the value even if no runtime location was emitted.
    lib.write_text(text.replace("int(#location().column)", "#line"))
    build(odin, root, "cache")
    lib.write_text("\n" + lib.read_text())
    compare(odin, root, generated=1)


def check_default_arguments(odin, root):
    src = root / "src"
    main = src / "main.odin"
    lib = src / "lib" / "lib.odin"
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

    for flags in [(), ("-debug",)]:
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


OBJC_COUNTER = """import "base:intrinsics"
import "base:runtime"
State :: struct {ctx: runtime.Context}
provider :: proc "contextless" (self: ^State) -> runtime.Context {return self.ctx}
@(objc_class="NSObject")
Object :: struct {using _: intrinsics.objc_object}
@(objc_class="Counter", objc_superclass=Object, objc_implement, objc_ivar=State, objc_context_provider=provider)
Counter :: struct {using _: Object}
@(objc_type=Counter, objc_name="read", objc_selector="NSObject", objc_is_class_method=true)
class_read :: proc "c" () -> i32 {return 1}
@(objc_type=Counter, objc_name="read", objc_selector="NSObject")
instance_read :: proc(self: ^Counter) -> i32 {return 2}
"""


def check_helper_names(odin):
    if sys.platform != "win32":
        return

    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        main = root / "main.odin"
        exe = root / "test.exe"
        # An aggregate copy can declare memmove before the explicit libc call.
        procs = [
            "move :: #force_no_inline proc(dst, src: ^[80]u8) {dst^ = src^}",
            "call :: #force_no_inline proc(dst, src: ^[80]u8) {libc.memmove(dst, src, 80)}",
        ]
        for order in (procs, reversed(procs)):
            main.write_text("""package main
import "core:c/libc"
""" + "\n".join(order) + """
main :: proc() {
    @(static) x: any = int(42)
    a, b, c: [80]u8
    a[0] = u8(x.(int))
    move(&b, &a)
    call(&c, &b)
    assert(c[0] == 42)
}
""")
            subprocess.run([odin, "build", main, "-file", "-o:none", "-use-separate-modules",
                            f"-out:{exe}"], check=True)
            subprocess.run([exe], check=True)

        # Both method kinds may implement the same selector on one class.
        main.write_text("package main\n" + OBJC_COUNTER + "main :: proc() {}\n")
        subprocess.run([odin, "build", main, "-file", "-target:darwin_amd64", "-use-single-module",
                        "-build-mode:llvm-ir", f"-out:{root}"], check=True)
        ir, = root.glob("*.ll")
        text = ir.read_bytes()
        for method in (b"+read", b"-read"):
            assert b'@"__$objc_method::Counter::' + method + b'"' in text

        # The selector has the same spelling as the superclass. Both must be registered.
        parent, = re.findall(rb"(%\w+) = call ptr @objc_lookUpClass\(", text)
        assert b"call ptr @objc_allocateClassPair(ptr " + parent + b"," in text
        selector, = re.findall(rb"(%\w+) = call ptr @sel_registerName\(", text)
        assert b'store ptr ' + selector + b', ptr @"__$objc_SEL::NSObject"' in text

        # Only the generated wrapper requests this offset, via its context provider.
        offset, = re.findall(rb"(%\w+) = call i64 @ivar_getOffset\(", text)
        assert b'store i64 ' + offset + b', ptr @"__$objc_ivar::Counter"' in text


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
    with tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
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


def check_overlay_reuse(odin):
    if sys.platform != "win32":
        return

    source = """package main
import "core:os"
a :: #force_no_inline proc(x: int) -> int {return x + 1}
b :: #force_no_inline proc(x: int) -> int {return x + 2}
c :: #force_no_inline proc(x: int) -> int {return x + 3}
main :: proc() {os.exit(a(10) + b(10) + c(10))}
"""
    for flags in [(), ("-debug",)]:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            main = root / "main.odin"
            exe = root / "app.exe"
            args = [odin, "build", main, "-file", f"-out:{exe}", *flags]

            def check(text, expected, generated=0, cached=0):
                main.write_text(text)
                result = subprocess.run([*args, f"-incremental:{root / 'cache'}", "-internal-reuse-overlays", "-show-timings"],
                                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
                assert result.returncode == 0, result.stdout
                if generated or cached:
                    assert f"Overlay reuse: {generated} generated, {cached} cached, 0 fallback" in result.stdout, result.stdout
                    assert re.search(r"LLVM modules: \d+ skipped, 0 generated", result.stdout), result.stdout
                else:
                    assert not re.search(r"Overlay reuse: [1-9]|[1-9]\d* cached,", result.stdout), result.stdout
                assert subprocess.run([exe]).returncode == expected, result.stdout
                subprocess.run(args, check=True)
                assert subprocess.run([exe]).returncode == expected

            check(source, 36)
            cache = project_cache(root / "cache")
            initial = set(cache.glob("*.obj"))
            changed = source.replace("+ 1", "+ 4")
            check(changed, 39, generated=1)
            check(changed, 39, cached=1)
            current = set(cache.glob("*.obj"))
            assert len(current) == len(initial) + 1
            if flags:
                digest = hashlib.md5(main.read_bytes()).digest()
                assert all(digest in p.read_bytes() for p in current - initial)

            # Identify the delta by its contents. The baseline defines main.
            patch, = [p for p in current - initial if b"main::main" not in p.read_bytes()]
            patch.write_bytes(b"damaged")
            check(changed, 39, generated=1)

            # Exercise cumulative edits, partial reverts, a warm hit and a
            # complete revert. No earlier delta may survive publication.
            for x, y in [(4, 5), (1, 5), (6, 5), (6, 2), (4, 2)]:
                text = source.replace("+ 1", f"+ {x}").replace("+ 2", f"+ {y}")
                check(text, 33 + x + y, generated=1)
                assert len(list(cache.glob("*.obj"))) == len(initial) + 1
            check(changed, 39, cached=1)
            check(source, 36)
            assert set(cache.glob("*.obj")) == initial

            # An unreadable baseline cannot be recovered from a warm patch.
            check(changed, 39, generated=1)
            module = patch.stem.rsplit("-", 1)[0]
            base, = [p for p in cache.glob("*.obj") if p != patch and p.stem.rsplit("-", 1)[0] == module]
            base.write_bytes(b"damaged")
            check(changed, 39)
            assert len(list(cache.glob("*.obj"))) == len(initial)
            check(source, 36, generated=1)

            # A changed static initializer cannot use storage from the baseline.
            static = source.replace("return x + 1", "@(static) n := 1; return x + n")
            check(static, 36)
            check(static.replace("n := 1", "n := 5"), 40)

            # Changing a writer's effects must invalidate any read-only answers.
            writer = source.replace("a ::", "counter: int\na ::")
            check(writer.replace("return x + 1", "counter = x; return counter + 1"), 36)
            check(writer.replace("return x + 1", "return x + 7"), 42)


def check_overlay_links(odin):
    if sys.platform != "win32":
        return

    source = """package main
import "core:os"
a :: #force_no_inline proc(x: int) -> int {return x + 1}
b :: #force_no_inline proc(x: int) -> int {
    nested :: #force_no_inline proc(y: int) -> int {return y + 2}
    identity := proc(y: int) -> int {return y}
    return nested(identity(x))
}
c :: #force_no_inline proc(x: $T) -> T {return x + 3}
saved := a
main :: proc() {
    os.exit(saved(10) + b(10) + c(10))
}
"""
    for flags in [(), ("-debug",)]:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            main = root / "main.odin"
            exe = root / "normal.exe"
            args = [odin, "build", main, "-file", f"-out:{exe}", "-keep-temp-files",
                    f"-verify-incremental:{root / 'cache'}", "-internal-verify-overlay-links", *flags]

            def check(text, expected, patched=0, fallback=0, static=None, lowered_bodies=None):
                main.write_text(text)
                p = subprocess.run(args, env=dict(os.environ, TEMP=temp, TMP=temp),
                                   stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
                assert p.returncode == 0, p.stdout
                modules = 1 if patched else 0
                summary = f"Overlay links: {modules} modules, {fallback} fallback, {patched} patched,"
                assert summary in p.stdout, p.stdout
                ir = re.search(r"Selective IR: (\d+) modules, (\d+) lowered, (\d+) full bodies", p.stdout)
                assert ir, p.stdout
                if patched:
                    count, lowered, full = map(int, ir.groups())
                    assert count == 1 and 0 < lowered <= full, p.stdout
                    if lowered_bodies is not None:
                        assert lowered == lowered_bodies < full, p.stdout
                assert subprocess.run([exe]).returncode == expected
                images = re.findall(r"Linked image (\w+): (\d+) code sections, (\d+) relocations, (\d+) unwind records", p.stdout)
                if not patched:
                    assert not images, p.stdout
                    return

                assert [row[0] for row in images] == ["reference", "overlay"], p.stdout
                assert all(int(n) > 0 for row in images for n in row[1:]), p.stdout
                folder = Path(re.search(r"Temporary files kept in (.*)", p.stdout)[1].strip())
                for name in ("reference.exe", "overlay.exe"):
                    assert subprocess.run([folder / name]).returncode == expected

                digest = hashlib.md5(main.read_bytes()).digest()
                for kind in ("full", "base", "patch"):
                    obj, = folder.glob(f"odin-{kind}-*.obj")
                    data = obj.read_bytes()
                    assert b".rdata$odin" not in data, obj
                    if "-debug" in flags:
                        assert digest in data, obj
                        if static is not None:
                            # S_LDATA32, type index, offset, section and local name.
                            assert re.search(rb"\x0c\x11.{10}" + static + b"\0", data, re.DOTALL), obj

            # Edits are relative to the original baseline. Changing a alone
            # retains b and both its local procedures, including the weak literal.
            check(source, 36)
            cache = project_cache(root / "cache")
            assert not (cache / "overlays.odinc").exists()
            assert not (cache / "procedures.tsv").exists()
            original = set(cache.glob("object-*.obj"))
            (cache / "cache.lock").write_bytes(b"\x01")
            args.append("-internal-profile-procedures")
            check(source.replace("+ 1", "+ 5"), 40, patched=1, lowered_bodies=1)
            args.pop()
            assert b"\nS\t" in (cache / "procedures.tsv").read_bytes()
            # The changed module replaces its ordinary object but keeps its baseline.
            current = set(cache.glob("object-*.obj"))
            replaced, = original - current
            module = replaced.stem.rsplit("-", 1)[0]
            baseline, = [p for p in original & current if p.stem.rsplit("-", 1)[0] == module]
            for a, b, patched in [(5, 2, 0), (5, 6, 4), (1, 6, 3), (1, 2, 0)]:
                check(source.replace("+ 1", f"+ {a}").replace("+ 2", f"+ {b}"), 33 + a + b,
                      patched, lowered_bodies=patched)

            # The manifest alone cannot certify a damaged COMDAT object.
            baseline.write_bytes(b"damaged")
            check(source.replace("+ 1", "+ 5"), 40)
            assert not baseline.exists()
            check(source, 36, patched=1)

            # Keep the address-taken definition in the baseline. The patch
            # still needs its body for an inline call, including a call-site
            # directive on an otherwise ordinary procedure.
            inline = """package main
import "core:os"
leaf :: proc(x: int) -> int {return x + 1}
extra :: #force_inline proc(x: int) -> int {return x + 2}
caller :: #force_no_inline proc(x: int) -> int {
    f := leaf
    return f(x) + extra(x) + (#force_inline leaf(x)) + 3
}
main :: proc() {os.exit(caller(1))}
"""
            check(inline, 10)
            check(inline.replace("+ 3", "+ 4"), 11, patched=1, lowered_bodies=3)
            check(inline.replace("+ 1", "+ 5"), 18, patched=2, lowered_bodies=3)

            # Passing the same local twice makes dropping the second copy
            # depend on whether the retained callee writes through another call.
            copies = """package main
import "core:os"
count: int
offset :: #force_no_inline proc() -> int {return 3}
sum :: #force_no_inline proc(a, b: [16]int) -> int {
    return a[0] + b[1] + offset()
}
caller :: #force_no_inline proc(x: int) -> int {
    values: [16]int
    values[0], values[1] = x, x
    return sum(values, values) + 1
}
main :: proc() {
    result := caller(10)
    os.exit(result + count)
}
"""
            check(copies, 24)
            args.append("-thread-count:1")
            changed = copies.replace("+ 1", "+ 2")
            check(changed, 25, patched=1, lowered_bodies=1)
            args.pop()
            manifest = cache / "manifest.odinc"
            before = manifest.read_bytes()
            writing = changed.replace("return 3", "count += 1; return 3")
            check(writing, 26, patched=2, lowered_bodies=2)
            check(writing.replace("+ 2", "+ 4"), 28, patched=2, lowered_bodies=2)
            check(changed, 25, patched=1, lowered_bodies=1)
            assert manifest.read_bytes() == before

            # The patch owns the static's debug record. Repeated edits must
            # keep its value shared and use the current source checksum.
            statics = """package main
import "core:os"
step :: #force_no_inline proc() -> int {
    @(static) running_total: int = 3
    running_total += 1
    return running_total
}
read :: #force_no_inline proc() -> int {return step()}
main :: proc() {os.exit(step() + read())}
"""
            check(statics, 9)
            for delta in (2, 3):
                check(statics.replace("+= 1", f"+= {delta}"), 6 + 3*delta, patched=1, static=b"running_total")

            # Each concrete outer owns two specializations of nested and one
            # anonymous procedure. Only the i32 group depends on the asset.
            groups = """package main
import "core:os"
a :: #force_no_inline proc(x: int) -> int {return x + 1}
outer :: #force_no_inline proc(x: $T) -> T {
    nested :: #force_no_inline proc(y: T, $K: int) -> T {
        when T == i32 {
            return y + T(K) + T(#load("data.txt")[0])
        } else {
            return y + T(K)
        }
    }
    identity := proc(y: T) -> T {return y + 2}
    return nested(identity(x), 3) + nested(x, 4)
}
main :: proc() {os.exit(a(1) + int(outer(i32(2))) + int(outer(i64(3))))}
"""
            data = root / "data.txt"
            data.write_bytes(b"ABC")
            check(groups, 160)
            check(groups.replace("+ 1", "+ 4"), 163, patched=1)
            data.write_bytes(b"DBC")
            check(groups, 166, patched=4)
            data.write_bytes(b"ABC")
            check(groups.replace("y + 2", "y + 5"), 166, patched=8)
            check(groups.replace("T(K)", "T(K+1)"), 164, patched=8)
            # Same number of members, different concrete instantiations.
            check(groups.replace("nested(x, 4)", "nested(x, 5)"), 162)

            # The static descriptor and its relocations are identical. Only the
            # referenced string changes. The next patch must use the new baseline.
            words = """package main
import "core:os"
read :: #force_no_inline proc(x: int) -> int {
    @(static) words := [2]string{"AAAA", "BBBB"}
    return int(words[x][0])
}
add :: #force_no_inline proc(x: int) -> int {return x + 1}
main :: proc() {os.exit(read(0) + add(10))}
"""
            check(words, 76)
            changed = words.replace("AAAA", "CCCC")
            check(changed, 78, fallback=1)
            check(changed.replace("+ 1", "+ 2"), 79, patched=1)

            # The retained procedure allocates a literal before the edited
            # procedure's writable slice backing in the full module only.
            slices = """package main
import "core:os"
first :: #force_no_inline proc(i: int) -> int {s := "prior"; return int(s[i])}
second :: #force_no_inline proc(i: int) -> int {
    @(static) names := []string{"A", "B"}
    return int(names[i][0]) + 1
}
main :: proc() {os.exit(first(0) + second(1))}
"""
            check(slices, 179)
            check(slices.replace("+ 1", "+ 2"), 180, patched=1, static=b"names", lowered_bodies=1)

            # The two buffers have identical initializers but distinct addresses.
            # A changed initializer cannot use the baseline's writable storage.
            buffers = """package main
import "core:os"
import "base:intrinsics"
first :: #force_no_inline proc(i: int) -> int {s := "prior"; return int(s[i])}
second :: #force_no_inline proc() -> int {
    a := intrinsics.constant_utf16_cstring("A")
    b := intrinsics.constant_utf16_cstring("A")
    a[0] = 10
    return int(a[0] + b[0]) + 1
}
main :: proc() {os.exit(first(0) + second())}
"""
            check(buffers, 188)
            check(buffers.replace("+ 1", "+ 2"), 189, patched=1, lowered_bodies=1)
            check(buffers.replace('cstring("A")', 'cstring("B")'), 189, fallback=1)

            # Growing the first string can move the retained array. When
            # patching second, verify the array and its string relocations
            # without requiring the preceding string in the patch.
            packed = """package main
import "core:os"
first :: #force_no_inline proc(i: int) -> int {s := "apple"; return int(s[i])}
second :: #force_no_inline proc(i: int) -> int {
    s := [8]string{"berry", "date", "pine", "pear", "peach", "lemon", "lime", "orange"}
    return int(s[i][0])
}
main :: proc() {os.exit(first(0) + second(0))}
"""
            check(packed, 195)
            check(packed.replace("apple", "cranberry"), 197, patched=1)
            check(packed.replace("berry", "fig"), 199, patched=1)

            # Inserting a literal must not rename unrelated private symbols.
            literals = """package main
import "core:os"
label :: #force_no_inline proc(x: int) -> int {s := "constant_A"; return int(s[x])}
scale :: #force_no_inline proc(x: f64) -> int {return int(x*2.5)}
asset :: #force_no_inline proc(x: int) -> int {s := #load("data.txt"); return int(s[x])}
add :: #force_no_inline proc(x: int) -> int {return x+1}
main :: proc() {os.exit(label(9) + scale(2) + asset(0) + add(3))}
"""
            check(literals, 139)
            check(literals.replace("x+1", "x+2"), 140, patched=1)
            check(literals.replace("constant_A", "constant_C"), 141, patched=1)
            check(literals.replace("2.5", "4.5"), 143, patched=1)
            data.write_bytes(b"ZBC")
            check(literals, 164, patched=1)
            data.write_bytes(b"ABC")
            extra = literals.replace('s := "constant_A"', 't := "new"; s := "constant_A"')
            check(extra.replace("return int(s[x])", "return int(s[x]) + int(t[x%3])", 1), 249, patched=1)


def check_shadow_overlays(odin, root):
    if sys.platform != "win32":
        return
    main = root / "src" / "main.odin"
    source = """package main
total: int
leaf :: #force_inline proc(x: int) -> int {return x + 1}
middle :: #force_inline proc(x: int) -> int {return leaf(x)}
caller :: #force_no_inline proc(x: int) -> int {
    nested :: #force_no_inline proc(y: int) -> int {return middle(y)}
    return nested(x)
}
regular :: #force_no_inline proc(x: int) -> int {return x - 2}
generic :: #force_no_inline proc(x: $T) -> T {return x + 3}
line :: #force_no_inline proc() -> int {return int(#location().line)}
main :: proc() {
    total = caller(1) + regular(2) + int(generic(i32(42))) + int(generic(i64(5))) + line()
}
"""

    def plan(text, *flags, minimum_selected=0):
        main.write_text(text)
        obj, log = build(odin, root, "verify", "-internal-verify-overlays",
                         "-internal-profile-procedures", "-internal-shuffle-global-entities:1879", *flags)
        full, _ = build(odin, root, "diagnostic", "-thread-count:1", *flags)
        assert obj == full and "0 missed," in log, log
        result = re.search(r"Overlay objects: (\d+) modules, (\d+) selected, (\d+) verified", log)
        assert result, log
        modules, selected, verified = map(int, result.groups())
        assert selected == verified, log
        if minimum_selected == 0:
            assert modules == selected == 0, log
        else:
            assert modules > 0 and selected >= minimum_selected, log
        profile = project_cache(root / "cache") / "procedures.tsv"
        rows = [line.split("\t") for line in profile.read_text(encoding="utf-8").splitlines()]
        names = {row[1]: row[-1] for row in rows if row[0] == "D"}
        return {names[row[1]]: row[2] for row in rows if row[0] == "S" and names[row[1]].startswith("main::")}

    for flags in [(), ("-debug",)]:
        cold = plan(source, *flags)
        assert set(cold.values()) == {"module"}
        changed = source.replace("x + 1", "x + 9")
        decisions = plan(changed, *flags, minimum_selected=4)
        assert decisions["main::leaf"] == "body"
        # The copy in nested invalidates the entire caller group.
        assert decisions["main::middle"] == decisions["main::caller"] == "inline"
        nested, = [name for name in decisions if name.startswith("main::caller.nested-")]
        assert decisions[nested] == "owner"
        assert decisions["main::regular"] == "keep"
        instances = [name for name in decisions if name.startswith("main::generic:")]
        assert len(instances) == 2 and all(decisions[name] == "keep" for name in instances)
        generic = changed.replace("x + 3", "x + 4")
        decisions = plan(generic, *flags, minimum_selected=2)
        assert all(decisions[name] == "body" for name in instances)
        moved = generic.replace("line ::", "\nline ::")
        decisions = plan(moved, *flags, minimum_selected=1)
        assert decisions["main::line"] == "position"
        assert decisions["main::regular"] == "keep"

        # Corruption in the overlay data invalidates the entire snapshot.
        manifest = project_cache(root / "cache") / "manifest.odinc"
        damaged = bytearray(manifest.read_bytes())
        damaged[-1] ^= 1
        manifest.write_bytes(damaged)
        assert set(plan(source, *flags).values()) == {"module"}
        _, log = build(odin, root, "cache", *flags)
        check_reuse(log)


def check_manifest_layout(snapshot):
    # Walk the on-disk format independently of the compiler's enum order.
    magic, kind, version, _, _, count, modules = struct.unpack_from("=4sHHQQQQ", snapshot)
    assert (magic, kind, version) == (b"ODNC", 1, 1)
    offset = 40
    names = []
    for _ in range(count):
        size = snapshot[offset]
        offset += 1
        names.append(snapshot[offset:offset+size].decode("ascii"))
        offset += size
    assert len(set(names)) == count
    assert set(names) == set("Inputs Checksums Loads Types Views Calls Roots Queries References "
                             "Linkage Locations Overlay Patch ObjC GlibcDefinitions".split())
    padding = -offset % 8
    assert snapshot[offset:offset+padding] == bytes(padding)
    words = memoryview(snapshot)[offset+padding:].cast("Q")
    ids = words[:2*modules:2]
    assert len(set(ids)) == modules and 0 not in ids
    pos = 2*modules
    for _ in range(modules):
        pos += 2  # Module fingerprint and object hash.
        for name in names:
            length = words[pos]
            if name in ("References", "Queries"):
                assert length % 2 == 0
            if name == "Patch":
                assert length in (0, 2)
            pos += 1 + length
    assert pos == len(words)


def check_profile_independence(odin, root):
    flag = "-internal-profile-procedures"
    main = root / "src" / "main.odin"
    main.write_text("""package main
total: int
leaf :: #force_inline proc(x: int) -> int {return x + 1}
caller :: #force_no_inline proc(x: int) -> int {return leaf(x)}
main :: proc() {total = caller(42)}
""")
    args = ["-thread-count:1"]
    objects, _ = build(odin, root, "cache", *args)
    cache = project_cache(root / "cache")
    manifest = cache / "manifest.odinc"
    snapshot = manifest.read_bytes()
    check_manifest_layout(snapshot)
    # Magic, invalid and unknown kinds, version, checksum and payload.
    for offset, mask in [(0, 1), (4, 1), (4, 3), (6, 3), (8, 1), (-1, 1)]:
        damaged = bytearray(snapshot)
        damaged[offset] ^= mask
        manifest.write_bytes(damaged)
        rebuilt, log = build(odin, root, "cache", *args)
        assert "Object cache: 0 reused," in log and rebuilt == objects, log
        assert manifest.read_bytes() == snapshot

    profile = cache / "procedures.tsv"
    profile.unlink(missing_ok=True)
    for mode in ["verify", "cache"]:
        for flags in [(flag,), ()]:
            result, log = build(odin, root, mode, *args, *flags)
            assert result == objects and manifest.read_bytes() == snapshot, log
            if mode == "cache":
                check_reuse(log)
            if flags:
                assert profile.is_file()
                profile.unlink()

    if sys.platform != "win32":
        return
    args.append("-internal-verify-overlays")
    result, log = build(odin, root, "verify", *args)
    assert result == objects and not profile.exists(), log
    snapshot = manifest.read_bytes()
    check_manifest_layout(snapshot)
    profile.write_bytes(b"stale")
    for flags in [(), (flag,)]:
        for options in [args, ["-thread-count:1"]]:
            result, log = build(odin, root, "verify", *options, *flags)
            assert result == objects and manifest.read_bytes() == snapshot, log
            if flags:
                assert b"\nP\t" in profile.read_bytes()
            else:
                assert profile.read_bytes() == b"stale"
    profile.unlink()
    profile.mkdir()
    try:
        result, log = build(odin, root, "verify", *args, flag)
        assert "Cannot write procedure profile" in log, log
        assert result == objects and manifest.read_bytes() == snapshot
    finally:
        profile.rmdir()


def check_procedure_profile(odin, root):
    flag = "-internal-profile-procedures"
    main = root / "src" / "main.odin"
    source = """package main
total: int
callbacks := [1]proc() -> int{proc() -> int {
    @(static) calls: int
    calls += 1
    return calls
}}
add :: proc(x: $T) -> T {return x + 1}
target :: #force_inline proc(x: i32 = 1) -> int {return int(x) + 2}
main :: proc() {
    total = callbacks[0]() + target() + int(add(i32(1))) + int(add(i64(2)))
    total += int(type_info_of(i32).size)
}
"""

    def profile(text, *flags):
        main.write_text(text)
        objects, _ = build(odin, root, "verify", flag, "-debug", *flags)
        decls, bodies = read_procedure_profile(project_cache(root / "cache") / "procedures.tsv")
        return objects, decls, bodies

    first, decls, bodies = profile(source, "-thread-count:1")
    again = profile(source, "-thread-count:8", "-internal-shuffle-global-entities:1879")
    assert (first, decls, bodies) == again
    assert len({v[0] for name, v in bodies.items() if name.startswith("main::add")}) == 2
    before = bodies["main::target"]
    assert "I" + before[0] in bodies["main::main"]
    assert any(edge.startswith("T") for edge in bodies["main::main"][6:])
    callback, = (v for name, v in bodies.items() if "callbacks::$anon" in name)
    assert all(int(field, 16) for field in callback[:5])
    assert any(edge.startswith("G") for edge in callback[6:])

    for flags in [(), (flag,)]:
        cached, msg = build(odin, root, "cache", "-debug", *flags)
        check_reuse(msg)
        assert first == cached
    path = project_cache(root / "cache") / "procedures.tsv"
    assert "\nP\t" not in path.read_text(encoding="utf-8")

    def target(old, new):
        return profile(source.replace(old, new))[2]["main::target"]

    body = target("+ 2", "+ 3")
    assert before[:3] == body[:3] and before[3] != body[3]
    default = target("= 1", "= 4")
    assert before[1] != default[1] and before[2] == default[2] and before[4] == default[4]
    abi = target("i32 = 1", "i64 = 1")
    assert before[2] != abi[2] and before[4] != abi[4]


def check_inlining(odin, root):
    src = root / "src"
    lib = src / "lib" / "lib.odin"
    (src / "main.odin").write_text("""package main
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
    src = root / "src"
    leaf = src / "leaf" / "leaf.odin"
    lib = src / "lib" / "lib.odin"
    main = src / "main.odin"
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
        leaf.write_text(source)
        first = compare(odin, root, *flags)
        compare(odin, root, *flags, generated=0)
        leaf.write_text(source.replace("+ 1", "+ 2"))
        changed = compare(odin, root, *flags, generated=3)
        assert first["main.obj"] != changed["main.obj"]

        # Adding or removing a static changes import eligibility alone.
        static = source.replace("return x + 1", "@(static) n: int = 3; return x + T(n)")
        leaf.write_text(static)
        compare(odin, root, *flags, generated=3)
        leaf.write_text(static.replace("= 3", "= 4"))
        compare(odin, root, *flags, generated=1)
        leaf.write_text(source)
        assert compare(odin, root, *flags, generated=3) == first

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
    lib.write_text(source)
    first = compare(odin, root, "-o:speed")
    lib.write_text(source.replace("+ 4", "+ 5"))
    compare(odin, root, "-o:speed", generated=1)
    lib.write_text(source.replace("+ 4", "+ 5").replace("+ 3", "+ 6"))
    changed = compare(odin, root, "-o:speed", generated=2)
    assert first["main.obj"] != changed["main.obj"]


def check_selective_imports(odin, root):
    src = root / "src"
    leaf = src / "leaf/leaf.odin"
    lib = src / "lib/lib.odin"
    main = src / "main.odin"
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
        leaf.write_text(add)
        first = compare(odin, root, *flags)
        compare(odin, root, *flags, generated=0)
        leaf.write_text(add.replace("+ 2", "+ 3"))
        changed = compare(odin, root, *flags)
        assert changed["main.obj"] != first["main.obj"]
        leaf.write_text(add)
        assert compare(odin, root, *flags) == first

        # The signature stays fixed when a body crosses the import limit.
        large = step.replace("return leaf.add(x)", "y := x; " + "y += 1; " * 64 + "return leaf.add(y)")
        lib.write_text(large)
        rejected = compare(odin, root, *flags)
        assert rejected["main.obj"] != first["main.obj"]
        lib.write_text(large.replace("+ 1}", "+ 2}"))
        compare(odin, root, *flags, generated=1)
        lib.write_text(step)
        assert compare(odin, root, *flags) == first

    # Ordinary loop calls can import larger bodies than specializations.
    ordinary = step.replace("x: $T) -> T", "x: int) -> int")
    caller = source.replace("int(lib.step(i32(i)))", "lib.step(i)")
    main.write_text(caller)
    lib.write_text(ordinary)
    first = compare(odin, root, "-o:speed")
    lib.write_text(ordinary.replace("+ 1", "+ 2"))
    changed = compare(odin, root, "-o:speed", generated=2)
    assert changed["main.obj"] != first["main.obj"]

    for declaration, call in (("step :: #force_no_inline proc", "lib.step("),
                              ("@(cold)\nstep :: proc", "lib.step("),
                              ("step :: proc", "#force_no_inline lib.step(")):
        main.write_text(caller.replace("lib.step(", call))
        text = ordinary.replace("step :: proc", declaration)
        lib.write_text(text)
        compare(odin, root, "-o:speed")
        lib.write_text(text.replace("+ 1", "+ 2"))
        compare(odin, root, "-o:speed", generated=1)


def check_loop_import_limits(odin, root):
    src = root / "src"
    main = src / "main.odin"
    lib = src / "lib/lib.odin"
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
            lib.write_text(accepted)
            first = compare(odin, root, opt)
            lib.write_text(rejected)
            blocked = compare(odin, root, opt, generated=2)
            assert blocked["main.obj"] != first["main.obj"]
            lib.write_text(rejected.replace("y + 1", "y + 2"))
            compare(odin, root, opt, generated=1)
            lib.write_text(accepted)
            assert compare(odin, root, opt, generated=2) == first

        # One loop call is enough for a large body. A later forced call
        # must still import it even when the module exceeds the limit.
        forced = call.replace("lib.step", "#force_inline lib.step")
        for extra in ("", call + forced):
            main.write_text(loop + extra + "}\n")
            lib.write_text(large)
            first = compare(odin, root, opt)
            lib.write_text(large.replace("y + 1", "y + 2"))
            changed = compare(odin, root, opt, generated=2)
            assert changed["main.obj"] != first["main.obj"]

        # Passing the callee as an argument is still only one direct call.
        main.write_text(loop.replace("lib.step(i)", "lib.step(i, rawptr(lib.step))") + "}\n")
        lib.write_text(large.replace("x: int", "x: int, f: rawptr"))
        compare(odin, root, opt)
        lib.write_text(lib.read_text().replace("y + 1", "y + 2"))
        compare(odin, root, opt, generated=2)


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
    lib = src / "lib" / "lib.odin"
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
    main.write_text(updated)
    changed = compare(odin, root, "-o:speed")
    assert first["lib.obj"] != changed["lib.obj"]

    # Rebuild each side while the other module is cached.
    main.write_text(updated.replace("v + 7", "v + 6"))
    owner = compare(odin, root, "-o:speed", generated=1)
    assert owner["lib.obj"] == changed["lib.obj"]
    original = lib.read_text()
    lib.write_text(original.replace("return f(x)", "return f(x) + 1"))
    caller = compare(odin, root, "-o:speed", generated=1)
    assert caller["lib.obj"] != owner["lib.obj"]
    lib.write_text(original)

    # Force multiple partitions with identical helper types in distinct parents.
    calls = "\n".join(f"    assert(outer(i32(4), {i}) == {11+2*i})" for i in range(55))
    main.write_text(source.replace("    assert(plain(2) == 12)", calls))
    objects = compare(odin, root, "-o:speed")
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


def check_instances(odin, root):
    src = root / "src"
    lib = src / "lib" / "lib.odin"
    lib.write_text("""package lib
Box :: struct($T: typeid) {v: T}
add :: #force_no_inline proc(b: Box($T), $n: int) -> int {return int(b.v) + n}
""")
    main = src / "main.odin"
    call = 'lib.add(lib.Box(i32){1}, 2)'
    source = 'package main\nimport "lib"\nresult: int\nmain :: proc() {result = %s}\n'
    main.write_text(source % call)
    first = compare(odin, root)

    # Padding a specialization must not move unrelated procedures between objects.
    original = lib.read_text()
    padding = "/*" + " " * (256*1024) + "*/"
    lib.write_text(original.replace("return", padding + "return"))
    if compare(odin, root, generated=1) != first:
        raise AssertionError("a comment changed the specialization partition")
    lib.write_text(original)
    compare(odin, root, generated=1)

    main.write_text(source % (call + " + 1"))
    compare(odin, root, generated=1)
    main.write_text(source % (call + " + lib.add(lib.Box(i64){3}, 4)"))
    added = compare(odin, root)
    if not any(added.get(k) != first.get(k) for k in added.keys() | first.keys() if k != "main.obj"):
        raise AssertionError("missing specialization")
    main.write_text(source % call)
    if compare(odin, root) != first:
        raise AssertionError("stale specialization after removing its last caller")

    # CodeView only needs a forward declaration of Box in the caller.
    main.write_text("""package main
import "lib"
item: lib.Box(i32)
main :: proc() {item.v = i32(lib.add(item, 2))}
""")
    compare(odin, root, "-debug")
    lib.write_text(lib.read_text().replace("+ n", "- n"))
    compare(odin, root, "-debug", generated=1)


def check_partition_boundaries(odin, root):
    src = root / "src"
    (src / "lib" / "lib.odin").write_text("""package lib
add :: #force_no_inline proc(x: int, $n: int) -> int {
    return (x + n) * 3 + (x - n) * 2
}
""")
    main = src / "main.odin"
    calls = "".join(f"    result = lib.add(result, {i})\n" for i in range(192))
    body = 'package main\nimport "lib"\nresult: int\nmain :: proc() {\n' + calls

    # Growing main raises the target part size without editing any specialization.
    # Each removed part can only merge into one surviving part.
    main.write_text(body + "}\n")
    first = compare(odin, root)
    main.write_text(body + "    result += 1\n" * 2048 + "}\n")
    fewer = compare(odin, root)
    old = {name for name in first if name.startswith("lib-")}
    new = {name for name in fewer if name.startswith("lib-")}
    if not new or not new < old:
        raise AssertionError("expected fewer library parts")
    if sum(first[name] != fewer[name] for name in new) > len(old - new):
        raise AssertionError("unrelated library parts changed during a merge")

    main.write_text(body + "}\n")
    if compare(odin, root) != first:
        raise AssertionError("splitting the library did not restore its original objects")


def check_manifest(odin, root):
    src = root / "src"
    alpha = src / "alpha"
    alpha.mkdir()
    extra = alpha / "alpha.odin"
    extra.write_text("package alpha\nvalue :: proc() -> int {return 2}\n")

    state = src / "state"
    state.mkdir()
    (state / "state.odin").write_text("package state\nx: int\n")
    lib = src / "lib" / "lib.odin"
    (lib.parent / "payload.bin").write_bytes(bytes(range(256)) * 4096)
    lib.write_text("""package lib
import "../state"
data :: #load("payload.bin")
read :: proc() -> int {
    b := data
    return int(b[state.x])
}
""")
    main = src / "main.odin"
    source = """package main
import "lib"
result: int
main :: proc() {result = lib.read()}
"""
    extended = source.replace('import "lib"', 'import "lib"\nimport "alpha"')
    extended = extended.replace("lib.read()", "lib.read() + alpha.value()")

    # Inserting alpha shifts the cached indices of state and the #load payload.
    main.write_text(source)
    first = compare(odin, root, "-debug")
    check_manifest_layout((project_cache(root / "cache") / "manifest.odinc").read_bytes())
    main.write_text(extended)
    added = compare(odin, root, "-debug", generated=2)
    compare(odin, root, "-debug", generated=0)
    main.write_text(source)
    restored = compare(odin, root, "-debug", generated=1)
    if restored != first or len(added) != len(first) + 1:
        raise AssertionError("module removal did not restore the original objects")

    # A removed module can be the only consumer of a shared debug record.
    extra.write_text("package alpha\nvalue :: proc() -> int {a: [][7]i16; return len(a)}\n")
    main.write_text(extended)
    compare(odin, root, "-debug")
    main.write_text(source)
    if compare(odin, root, "-debug") != first:
        raise AssertionError("stale shared debug type from a removed module")


def check_local_symbols(odin, root):
    main = root / "src" / "main.odin"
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
    if before != after:
        raise AssertionError([k for k in before.keys() | after.keys() if before.get(k) != after.get(k)])

    exe = root / "literals.exe"
    cache = root / "literal-cache"
    expected = None
    for text in (source, "// shift\n" + source):
        main.write_text(text)
        # The type IDs stay put, but the named RTTI record must follow the new line.
        for mode, threads in (("incremental", 8), ("verify-incremental", 4)):
            args = [odin, "build", main.parent, "-debug", f"-out:{exe}", f"-thread-count:{threads}",
                    f"-internal-shuffle-global-entities:{threads}", "-show-timings", f"-{mode}:{cache}"]
            p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            if p.returncode:
                raise AssertionError(p.stdout)
            if mode == "verify-incremental":
                counts = re.search(r"(\d+) generated, (\d+) verified", p.stdout)
                if counts is None or counts[1] != counts[2]:
                    raise AssertionError(p.stdout)
            ids = subprocess.check_output([exe])
            if expected is None:
                expected = ids
            elif ids != expected:
                raise AssertionError("procedure-valued parameters changed identity")


def check_shared_statics(odin, root):
    src = root / "src"
    lib = src / "lib" / "lib.odin"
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
    for flags in ([], ["-debug"]):
        main.write_text(program)
        for case in ("base", "shift", "edit"):
            lib.write_text(source if case == "base" else "/* shifted */" + source)
            if case == "edit":
                main.write_text(program.replace("42", "43"))
            for mode, threads in (("incremental", 8), ("verify-incremental", 2)):
                args = [odin, "build", src, *flags, f"-out:{exe}", f"-thread-count:{threads}",
                        f"-internal-shuffle-global-entities:{threads}", "-show-timings", f"-{mode}:{cache}"]
                p = subprocess.run(args, capture_output=True, text=True)
                if p.returncode:
                    raise AssertionError(p.stdout + p.stderr)
                subprocess.run([exe], check=True)
                counts = re.search(r"(\d+) generated, (\d+) verified", p.stdout + p.stderr)
                if mode == "verify-incremental":
                    if counts is None or counts[1] != counts[2]:
                        raise AssertionError(p.stdout + p.stderr)
                elif case == "edit" or (case == "shift" and not flags):
                    if counts is None or int(counts[1]) != int(case == "edit"):
                        raise AssertionError(p.stdout + p.stderr)


def check_lexical_scopes(odin, root):
    # Same-named sibling procedures, nested inside type and constant specializations.
    main = root / "src" / "main.odin"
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
    if len(expected) != 18 or len(set(expected)) != 18:
        raise AssertionError("local type identities collided")

    flags = ["-debug", "-thread-count:8", "-internal-shuffle-global-entities:1879",
             f"-incremental:{root / 'scope-cache'}"]
    moved = source.replace("collect ::", "unused :: proc() { if true {} }\ncollect ::")
    for text in (source, moved, moved.replace("Local ::", "   Local ::")):
        if ids(text, *flags) != expected:
            raise AssertionError("local type identities changed with source offsets or checking order")


def check_codeview_checksums(odin, root):
    src = root / "src"
    main = src / "main.odin"
    helper = src / "helper.odin"
    program = "package main\nmain :: proc() {helper()}\n"
    function = "package main\nhelper :: proc() {assert(true)}\n"
    main.write_text(program)
    helper.write_text(function)
    before, _ = build(odin, root, "cache", "-debug")
    # Older LLVM builds omit checksums. Only ordinary AMD64 COFF is supported.
    if before["main.obj"][:2] != b"\x64\x86" or hashlib.md5(main.read_bytes()).digest() not in before["main.obj"]:
        helper.unlink()
        return

    original = cached_main_object(root, before)
    # Both files share one .debug$S section. Patch one digest, both, then revert.
    for a, b in (("// one", ""), ("// two", "// both"), ("", "")):
        main.write_text(program + a)
        helper.write_text(function + b)
        patched, log = build(odin, root, "cache", "-debug", "-thread-count:4")
        check_reuse(log, patched=1)
        if original.exists() != (a == b == ""):
            raise AssertionError("expected only the current checksum variant in the cache")
        if (patched == before) != (a == b == ""):
            raise AssertionError("only the revert should reproduce the original object")

        # The next build must reuse the new manifest without patching a second time.
        if compare(odin, root, "-debug", generated=0) != patched:
            raise AssertionError("patched objects differ from fresh emission")

    # Verification must also exercise the patch when starting from the old manifest.
    helper.write_text(function + "// verify")
    fresh, log = build(odin, root, "verify", "-debug")
    if "CodeView checksums: 1 patched" not in log or f"{len(fresh)} verified," not in log:
        raise AssertionError(log)

    # A checksum-only edit still needs LLVM if the previous object is missing.
    cached_main_object(root, fresh).unlink()
    helper.write_text(function + "// missing")
    compare(odin, root, "-debug", generated=1)

    # Moving a line changes debug locations. It must never be a patch candidate.
    main.write_text("\n" + program)
    compare(odin, root, "-debug", generated=1)

    # Remapped paths must regenerate the object even for checksum-only changes.
    flags = ("-debug", f"-path-prefix-map:{src}=.")
    build(odin, root, "cache", *flags)
    helper.write_text(function + "// remapped")
    compare(odin, root, *flags, generated=1)
    helper.unlink()


def check_source_locations(odin, root):
    main = root / "src" / "main.odin"
    lib = root / "src" / "lib" / "lib.odin"
    other = lib.with_name("other.odin")

    # A public declaration's line can be observable in another module without -debug.
    main.write_text("""package main
import "lib"
main :: proc() {assert(#location(lib.work).line > 0)}
""")
    lib.write_text("package lib\nwork :: proc() {}\n")
    build(odin, root, "cache")
    lib.write_text("package lib\n\nwork :: proc() {}\n")
    compare(odin, root)

    # The printed expression includes the literal's offset even when its line and column are unchanged.
    for default, arg in (("#caller_expression", ""), ("#caller_expression(f)", "f = ")):
        source = f"""package main
show :: proc(f: proc(), text := {default}) -> string {{return text}}
main :: proc() {{assert(len(show({arg}proc() {{}})) > 0)}}
"""
        main.write_text(source)
        build(odin, root, "cache")
        main.write_text("/*shift*/" + source)
        compare(odin, root)

    main.write_text('package main\nimport "lib"\nmain :: proc() {lib.work()}\n')
    source = """package lib
finish :: proc() {}
@(deferred_none=finish)
work :: proc() {}
"""
    lib.write_text(source)
    build(odin, root, "cache", "-debug")
    lib.write_text(source.replace("work ::", "\nwork ::"))
    compare(odin, root, "-debug")

    # Keep both files present while the shared definition changes line, then file.
    main.write_text('package main\nimport "lib"\nmain :: proc() {x: lib.Item; assert(x.value == 0)}\n')
    record = "Item :: struct {value: int}\n"
    other.write_text("package lib\n")
    lib.write_text("package lib\n" + record)
    build(odin, root, "cache", "-debug")
    lib.write_text("package lib\n\n" + record)
    compare(odin, root, "-debug")
    lib.write_text("package lib\n")
    other.write_text("package lib\n\n" + record)
    compare(odin, root, "-debug")
    compare(odin, root, "-debug", generated=0)
    other.unlink()

    # A generated type belongs to its generic's source, even when instantiated elsewhere.
    main.write_text("""package main
import "lib"
main :: proc() {
    a: lib.Box(int)
    b: lib.Box(f32)
    assert(a.value == 0 && b.value == 0)
}
""")
    source = "package lib\nBox :: struct($T: typeid) {value: T}\n"
    lib.write_text(source)
    build(odin, root, "cache", "-debug")
    lib.write_text(source.replace("Box ::", "\nBox ::"))
    compare(odin, root, "-debug")
    compare(odin, root, "-debug", generated=0)

    # Move only the identifier of a polymorphic procedure, then an enclosing literal.
    main.write_text('package main\nimport "lib"\nmain :: proc() {lib.work(1)}\n')
    source = """package lib

work ::
proc(x: $T) {
    f := proc() {
        g := proc() {assert(true)}
        g()
    }
    f()
}
"""
    lib.write_text(source)
    build(odin, root, "cache", "-debug")
    source = source.replace("\nwork ::\n", "work ::\n\n")
    lib.write_text(source)
    compare(odin, root, "-debug")
    lib.write_text(source.replace("f := proc() {\n", "f :=\nproc() {"))
    compare(odin, root, "-debug")


def check_debug_types(odin, root):
    src = root / "src"
    lib = src / "lib" / "lib.odin"
    main = src / "main.odin"
    source = """package lib
value :: proc(x: $T) -> T {
    Local :: struct {v: T}
    item := Local{x}
    rows := []Local{item}
    return rows[0].v
}
"""
    lib.write_text(source)
    main.write_text("""package main
import "lib"
result: int
main :: proc() {result = lib.value(1) + int(lib.value(i32(2)))}
""")
    compare(odin, root, "-debug")
    # Moving the block preserves both local type identities but changes the file checksum.
    source = source.replace("-> T {", "-> T  {")
    lib.write_text(source)
    compare(odin, root, "-debug", generated=1)

    # The slice also needs the new definition, even though its name is unchanged.
    lib.write_text(source.replace("v: T", "v: T, n: int").replace("Local{x}", "Local{x, 3}"))
    compare(odin, root, "-debug", generated=1)

    # The local type escapes into a specialization defined in a different package.
    lib.write_text("""package lib
read :: #force_no_inline proc(a: []$T) -> int {return int(a[0].v)}
""")
    source = """package main
import "lib"
result: int
main :: proc() {
    Local :: struct {v: i32}
    xs := []Local{{1}}
    result = lib.read(xs)
}
"""
    main.write_text(source)
    compare(odin, root, "-debug")
    main.write_text(source.replace("{{1}}", "{{2}}"))
    compare(odin, root, "-debug", generated=1)
    main.write_text(source.replace("v: i32", "v: i64"))
    compare(odin, root, "-debug", generated=2)

    # Both modules request the same shared record. Losing one request is
    # harmless, losing the last one must update the shared definitions.
    lib.write_text("""package lib
read :: proc(x: int) -> int {
    a: [][7]i16
    return x + len(a)
}
""")
    main.write_text("""package main
import "lib"
result: int
main :: proc() {
    a: [][7]i16
    result = lib.read(len(a))
}
""")
    compare(odin, root, "-debug")
    main.write_text(main.read_text().replace("    a: [][7]i16\n", "").replace("len(a)", "1"))
    shared = compare(odin, root, "-debug", generated=1)
    lib.write_text(lib.read_text().replace("    a: [][7]i16\n", "").replace(" + len(a)", ""))
    removed = compare(odin, root, "-debug")
    if not any(removed.get(k) != v for k, v in shared.items() if "$debug_types" in k):
        raise AssertionError("the last debug type request was lost")


def check_debug_type_replay(odin, root):
    # The consumer sees the file of the forward declaration. Only the shared
    # definition sees its line. Keep both files present when moving the type.
    lib = root / "src/lib/lib.odin"
    other = lib.with_name("other.odin")
    header = "package lib\n"
    node = "Node :: struct {next: ^Node, value: int}\n"
    lib.write_text(header + node)
    other.write_text(header)
    (root / "src/main.odin").write_text("""package main
import "lib"
result: int
main :: proc() {
    p: ^lib.Node
    if p != nil {result = p.value}
}
""")
    original = compare(odin, root, "-debug")
    parts = [k for k in original if "$debug_types$" in k]
    assert parts

    # No fresh consumer will supply the initial requests.
    cache = project_cache(root / "cache")
    entry = next(cache.glob("object-*$debug_types$*-*.obj"))
    entry.unlink()
    assert compare(odin, root, "-debug", generated=len(parts)) == original
    entry.write_bytes(b"broken")
    assert compare(odin, root, "-debug", generated=len(parts)) == original

    lib.write_text(header + "\n" + node)
    moved = compare(odin, root, "-debug", generated=len(parts))
    assert any(original[k] != moved[k] for k in parts)

    # The old request can no longer be resolved. Regenerate its consumer too.
    lib.write_text(header)
    other.write_text(header + node)
    compare(odin, root, "-debug", generated=len(parts) + 1)
    compare(odin, root, "-debug", generated=0)
    other.unlink()


def check_darwin(odin):
    for arch in ("amd64", "arm64"):
        for debug in [(), ("-debug",)]:
            with tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                flags = [f"-target:darwin_{arch}", *debug]
                lib = root / "src/lib/value.odin"
                lib.parent.mkdir(parents=True)
                (root / "src/main.odin").write_text('package main\nimport "lib"\nmain :: proc() {_ = lib.value()}\n')
                header = 'package lib\nimport "base:intrinsics"\n'
                value = "value :: proc() -> i32 {return 2}\n"

                lib.write_text(header + value.replace("return 2", "return 1"))
                original = compare(odin, root, *flags)
                assert compare(odin, root, *flags, generated=0) == original
                lib.write_text(header + value)
                edited = compare(odin, root, *flags, generated=1)
                assert edited["lib.obj"] != original["lib.obj"]

                cache = project_cache(root / "cache")
                if debug:
                    parts = sum("$debug_types$" in name for name in edited)
                    next(cache.glob("object-*$debug_types$*-*.o")).unlink()
                    assert compare(odin, root, *flags, generated=parts) == edited

                check_objc_reuse(odin, root, flags)


def check_objc_reuse(odin, root, flags):
    main = root / "src/main.odin"
    lib = root / "src/lib/value.odin"
    manifest = project_cache(root / "cache") / "manifest.odinc"
    header = 'package main\nimport "lib"\nimport "base:intrinsics"\n'
    call = header + 'main :: proc() {lib.use()}\n'
    source = 'package lib\nimport "base:intrinsics"\nuse :: proc() {_ = intrinsics.objc_find_selector("alpha")}\n'

    def check(library, caller=call, misses=None, *, retry=False):
        lib.write_text(library)
        main.write_text(caller)
        # Verify the same edit against an independent snapshot, before it becomes a warm hit.
        cached, log = build(odin, root, "cache", "-thread-count:8", *flags)
        full, _ = build(odin, root, "diagnostic", "-thread-count:1", *flags)
        verified, report = build(odin, root, "verify", "-thread-count:4",
                                 "-internal-shuffle-global-entities:1879", *flags, cache=root / "shadow")
        assert cached == full == verified, [k for k in cached.keys() | full.keys() | verified.keys()
                                           if not cached.get(k) == full.get(k) == verified.get(k)]
        assert "LLVM modules: 0 skipped," in report and "Object cache: 0 reused," in report, report
        if misses is not None:
            # Verification emits all modules up front and can still check individual candidates.
            assert f", {len(full)-misses} verified," in report, report
            if retry:
                check_retry(log, len(full))
            else:
                assert f"Object cache: {len(full)-misses} reused, {misses} generated," in log, log
            if misses == 0:
                check_reuse(log)
        return full

    def replay(expected):
        # No fresh consumer can supply the startup requests.
        entry, = manifest.parent.glob("object-builtin-*.o")
        entry.unlink()
        cached, log = build(odin, root, "cache", "-thread-count:2", *flags)
        assert cached == expected and f"Object cache: {len(expected)-1} reused, 1 generated," in log, log
        assert re.search(r"LLVM modules: [1-9]\d* skipped, 1 generated", log), log

    first = check(source)
    assert b"alpha" in manifest.read_bytes()
    assert check(source, misses=0) == first
    replay(first)
    # Class and selector namespaces can contain the same spelling.
    mixed = source.replace('find_selector("alpha")', 'find_class("alpha"); _ = intrinsics.objc_find_selector("alpha")')
    replay(check(mixed))
    assert check(source)["builtin.obj"] == first["builtin.obj"]
    # Requesting the same selector in two modules leaves startup unchanged.
    duplicate = call.replace("lib.use()", 'lib.use(); _ = intrinsics.objc_find_selector("alpha")')
    assert check(source, duplicate, 1)["builtin.obj"] == first["builtin.obj"]
    renamed = source.replace("alpha", "omega")
    both = check(renamed, duplicate, 2, retry=True)
    assert b"alpha" in both["builtin.obj"] and b"omega" in both["builtin.obj"]
    # Remove the only module that requests omega.
    single = check(renamed, duplicate.replace('import "lib"', '').replace("lib.use(); ", ""))
    assert b"omega" not in single["builtin.obj"] and b"omega" not in manifest.read_bytes()
    assert b"alpha" in single["builtin.obj"]

    # Removing a package can leave every surviving module eligible for reuse.
    # Only the last request for a name should invalidate startup.
    exported = source.replace("use :: proc()", '@(export)\nuse :: proc "c" ()')
    imported = header.replace('import "lib"', '@(require) import "lib"')
    imported += 'main :: proc() {_ = intrinsics.objc_find_selector("keep")}\n'
    removed = imported.replace('@(require) import "lib"', "")
    debug_miss = int("-debug" in flags)
    check(exported, imported)
    dropped = check(exported, removed, 1 + debug_miss, retry=True)
    assert b"alpha" not in dropped["builtin.obj"]
    shared = exported.replace("alpha", "keep")
    check(shared, imported)
    assert check(shared, removed, debug_miss) == dropped

    # Only the binding changes. The caller inherits a class method through using.
    bindings = """package lib
import "base:intrinsics"
@(objc_class="Father")
Parent :: struct {using _: intrinsics.objc_object}
@(objc_class="First")
Child :: struct {using _: Parent}
foreign import objc "system:objc"
foreign objc {
    @(objc_type=Parent, objc_name="read", objc_selector="getA", objc_is_class_method=true)
    Parent_read :: proc() -> i32 ---
    @(objc_type=Parent, objc_name="other", objc_selector="getC", objc_is_class_method=true)
    Parent_other :: proc() -> i32 ---
}
"""
    caller = header + "result: i32\nmain :: proc() {result = lib.Child.read()}\n"
    original = check(bindings, caller)
    replay(original)
    changed = bindings.replace("getA", "getB")
    method = check(changed, caller, 2, retry=True)
    receiver = check(changed.replace("First", "Other"), caller, 2, retry=True)
    for name in ("main.obj", "builtin.obj"):
        assert original[name] != method[name] and method[name] != receiver[name]
    # Swapping two bindings changes the caller without changing its set of requests.
    pair = caller.replace("lib.Child.read()", "lib.Child.read() - lib.Child.other()")
    swapped = changed.replace("getC", "getA").replace("getB", "getC")
    before = check(bindings, pair)
    after = check(swapped, pair, 1)
    assert before["main.obj"] != after["main.obj"] and before["builtin.obj"] == after["builtin.obj"]

    direct = caller.replace("lib.Child.read()", 'intrinsics.objc_send(i32, lib.Child, "getB")')
    check(changed, direct)
    check(changed.replace("First", "Third"), direct)
    poly = header + """get :: proc($T: typeid) -> i32 {return T.read()}
result: i32
main :: proc() {result = get(lib.Child)}
"""
    check(bindings, poly)
    check(changed.replace("First", "Other"), poly)

    counter = "package lib\n" + OBJC_COUNTER + "use :: proc() {}\n"
    original = check(counter)
    for symbol in (b"objc_lookUpClass", b"sel_registerName", b"ivar_getOffset", b"objc_method::Counter::-read"):
        assert symbol in original["builtin.obj"], symbol
    replay(original)
    assert check(counter, misses=0) == original
    body = check(counter.replace("return 2", "return 3"))
    assert original["builtin.obj"] == body["builtin.obj"] and original["lib.obj"] != body["lib.obj"]
    for edit in (counter.replace('objc_selector="NSObject"', 'objc_selector="fetch"'),
                 counter.replace("ctx: runtime.Context", "ctx: runtime.Context, extra: int"),
                 counter.replace("provider ::", "other ::").replace("=provider)", "=other)"),
                 counter.replace("-> i32", "-> f32")):
        assert check(edit)["builtin.obj"] != original["builtin.obj"]
    subclass = counter.replace("return 2", "return intrinsics.objc_super(self)->fetch()") + """
foreign import objc "system:objc"
foreign objc {
    @(objc_type=Object, objc_selector="fetch", objc_name="fetch")
    fetch :: proc(self: ^Object) -> i32 ---
}
"""
    parent = check(subclass)
    other = check(subclass.replace('objc_class="NSObject"', 'objc_class="MyObject"'))
    assert other["builtin.obj"] != parent["builtin.obj"]
    ivar = call.replace("lib.use()", "self: ^lib.Counter; _ = intrinsics.objc_ivar_get(self)")
    # The explicit ivar is the sole source of an offset request without an Odin wrapper.
    explicit = counter.replace("instance_read :: proc(", 'instance_read :: proc "c" (')
    replay(check(explicit, ivar))
    replay(check(counter, ivar))
    assert b"Counter" in manifest.read_bytes()
    check(counter.replace('objc_class="Counter"', 'objc_class="Changed"'), ivar)
    assert b"Changed" in manifest.read_bytes()

    # Returning to plain Odin must drop all Objective-C registrations.
    main.write_text("package main\nmain :: proc() {}\n")
    plain = compare(odin, root, *flags)
    assert compare(odin, root, *flags, generated=0) == plain


def check_glibc_versions(odin):
    # LLVM lowers this intrinsic to a call without declaring memcpy in the IR.
    consumer = """package consumer
import "base:intrinsics"
foreign import dl "system:dl"
foreign dl {dlopen :: proc "c" (file: cstring, flags: i32) -> rawptr ---}
@(export)
open_library :: proc "c" () -> rawptr {return dlopen(nil, 0)}
@(export)
copy_bytes :: proc "c" (dst, src: rawptr, n: int) {intrinsics.mem_copy_non_overlapping(dst, src, n)}
"""
    base = "package owner\ntouch :: proc() {}\n"
    definition = base + """@(link_name="memcpy", linkage="strong", require)
my_copy :: proc "c" (dst, src: rawptr, n: int) -> rawptr {return dst}
"""
    binding = """package owner
foreign import custom "system:c"
foreign custom {
    @(link_name="memcpy")
    my_copy :: proc "c" (dst, src: rawptr, n: int) -> rawptr ---
}
touch :: proc() {my_copy(nil, nil, 0)}
"""
    for flags in [(), ("-debug",)]:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "src"
            (src / "consumer").mkdir(parents=True)
            (src / "owner").mkdir()
            main = src / "main.odin"
            caller = src / "consumer/copy.odin"
            owner = src / "owner/provider.odin"
            main.write_text('package main\nimport "consumer"\nimport "owner"\nmain :: proc() {owner.touch()}\n')
            caller.write_text(consumer)
            owner.write_text(base)

            def check(version="2.17", *, pinned=True, generated=None, retry=False):
                args = ["-target:linux_amd64", f"-minimum-glibc-version:{version}", *flags]
                cached, log = build(odin, root, "cache", *args)
                full, _ = build(odin, root, "diagnostic", *args)
                assert cached == full, [k for k in cached.keys() | full.keys() if cached.get(k) != full.get(k)]
                if retry:
                    check_retry(log, len(full))
                elif generated is None:
                    assert "Object cache: 0 reused," in log, log
                elif generated == 0:
                    check_reuse(log)
                else:
                    assert f" reused, {generated} generated," in log, log
                obj = cached["consumer.obj"]
                assert (b"memcpy@GLIBC_2.14\0" if pinned else b"memcpy\0") in obj
                assert (b"memcpy@GLIBC_" in obj) == pinned
                assert (b"dlopen@GLIBC_2.34\0" if version == "2.34" else b"dlopen@GLIBC_2.2.5\0") in obj

            check()
            check(generated=0)
            check("2.34")
            check("2.34", generated=0)
            check()

            # Editing the owner changes the pin in the otherwise unchanged caller.
            owner.write_text(definition)
            check(pinned=False, retry=True)
            check(pinned=False, generated=0)
            # Only the caller regenerates. The cached owner must still suppress the pin.
            caller.write_text(consumer.replace("src, n)", "src, n+1)"))
            check(pinned=False, generated=1)
            owner.write_text(base)
            check(retry=True)

            # Changing just the library binding leaves the procedure signature intact.
            owner.write_text(binding)
            check(generated=1)
            owner.write_text(binding.replace("system:c", "system:other"))
            check(pinned=False)
            check(pinned=False, generated=0)
            owner.write_text(binding)
            check()

            # Removing the entire defining package also removes its exclusions.
            owner.write_text(definition)
            check(pinned=False, retry=True)
            main.write_text('package main\nimport "consumer"\nmain :: proc() {}\n')
            check()
            check(generated=0)


def check_elf_debugger(odin):
    # The GDB script is an optional input to the default module, outside the Odin sources.
    flags = ("-target:linux_amd64", "-debug")
    with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ):
        root = Path(tmp)
        odin_root = Path(os.environ.get("ODIN_ROOT", Path(odin).resolve().parent))
        shutil.copytree(odin_root / "base", root / "base")
        for name in ("core", "vendor", "shared", "src"):
            (root / name).mkdir()
        os.environ["ODIN_ROOT"] = tmp
        (root / "src/main.odin").write_text("package main\nmain :: proc() {}\n")
        script = root / "base/runtime/odin_debugger.py"
        script.unlink(missing_ok=True)
        original = compare(odin, root, *flags)
        if b".debug_gdb_scripts" in original["builtin.obj"]:
            raise AssertionError("embedded a missing GDB script")

        # Same length so a content change cannot be detected by file size alone.
        for contents in (b"# debugger A\n", b"# debugger B\n"):
            script.write_bytes(contents)
            edited = compare(odin, root, *flags, generated=1)
            if b"odin_debugger.py\n" + contents not in edited["builtin.obj"]:
                raise AssertionError("stale embedded GDB script")
            compare(odin, root, *flags, generated=0)

        script.unlink()
        if compare(odin, root, *flags, generated=1) != original:
            raise AssertionError("removing the GDB script did not restore the original objects")


def check_debug_typeid(odin, root):
    # The debugger's typeid enum includes anonymous types even when no named type changes.
    main = root / "src/main.odin"
    main.write_text("""package main
import "base:runtime"
get :: proc() -> typeid {return typeid_of([77]int)}
main :: proc() {runtime.print_int(type_info_of(get()).size)}
""")
    original = compare(odin, root, "-debug")
    enum, = (name for name in original if "$debug_typeid" in name)

    # Only main, the runtime table and the debugger's enum need regenerating.
    main.write_text(main.read_text().replace("[77]", "[78]"))
    edited = compare(odin, root, "-debug", generated=3)
    if b"[77]int" not in original[enum] or b"[77]int" in edited[enum] or b"[78]int" not in edited[enum]:
        raise AssertionError("stale typeid enumerators")
    if any(edited.get(name) != data for name, data in original.items() if "$debug_types$" in name):
        raise AssertionError("changing typeid changed a shared debug definition")

    # No consumer will queue a debug type request when every other module is cached.
    entry, = project_cache(root / "cache").glob("object-*$debug_typeid-*.obj")
    entry.unlink()
    if compare(odin, root, "-debug", generated=1) != edited:
        raise AssertionError("failed to reconstruct the typeid enum independently")
    compare(odin, root, "-debug", generated=0)


def check_link(odin, root):
    src = root / "src"
    lib = src / "lib" / "lib.odin"
    main = src / "main.odin"
    cache = root / "link-cache"
    exe = root / "test.exe"
    seed = src / "seed" / "seed.odin"
    seed.parent.mkdir()
    seed.write_text('package seed\nfirst :: proc "contextless" () -> int {return 1}\nn := 1\n')
    lib.write_text("""package lib
import "../seed"
initial :: proc "contextless" () -> int {return 41}
state := initial() + seed.n - 1
read :: proc "contextless" ($T: typeid) -> T {return T(state)}
""")
    main.write_text("""package main
import "lib"
result := lib.read(int) + 1
main :: proc() {
    assert(result == 42)
}
""")

    def link(mode="incremental"):
        args = [odin, "build", src, f"-out:{exe}", "-show-timings", f"-{mode}:{cache}"]
        p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if p.returncode:
            raise AssertionError(p.stdout)
        subprocess.run([exe], check=True)
        return p.stdout

    link()
    exe.unlink()
    if not re.search(r"LLVM modules: [1-9]\d* skipped, 0 generated", link()):
        raise AssertionError("warm link ran LLVM")

    # A new initialization run precedes lib and main. Only seed and startup change.
    seed.write_text(seed.read_text().replace("n := 1", "n := first()"))
    log = link()
    assert ", 2 generated," in log, log
    link("verify-incremental")
    main.write_text(main.read_text().replace("42", "43").replace("+ 1", "+ 2"))
    link()
    link("verify-incremental")
    lib.write_text(lib.read_text().replace("41", "40"))
    main.write_text(main.read_text().replace("43", "42"))
    link()
    link("verify-incremental")
    manifest = project_cache(cache) / "manifest.odinc"
    manifest.write_bytes(manifest.read_bytes()[:-1])
    if "Object cache: 0 reused," not in link():
        raise AssertionError("accepted a truncated manifest")


def check_volatile(odin, root):
    src = root / "src"
    lib = src / "lib" / "lib.odin"
    lib.write_text("""package lib
Stamp :: ODIN_COMPILE_TIMESTAMP
Next :: Stamp + 1
state: i64 = Next
stable :: #force_no_inline proc() -> i64 {return 1}
read :: #force_no_inline proc($T: typeid) -> T {return T(Next) + T(stable())}
""")
    main = src / "main.odin"
    main.write_text("""package main
import "lib"
direct :: #force_no_inline proc() -> i64 {return ODIN_COMPILE_TIMESTAMP}
main :: proc() {
    assert(direct() + 1 == lib.state)
    assert(lib.read(i64) == lib.state + lib.stable())
}
""")
    for flags in [(), ("-debug",), ("-o:size",)]:
        full, _ = build(odin, root, "full", *flags)
        if any("$volatile" in name for name in full):
            raise AssertionError("volatile split without object caching")
        first, _ = build(odin, root, "cache", *flags)
        second, log = build(odin, root, "cache", *flags)
        changed = {k for k in first.keys() | second.keys() if first.get(k) != second.get(k)}
        if changed != {"builtin$volatile.obj"} or ", 1 generated," not in log:
            raise AssertionError((changed, log))
        if not re.search(r"LLVM modules: \d+ skipped, 1 generated", log):
            raise AssertionError(log)
        if "main.obj" not in second or "lib.obj" not in second:
            raise AssertionError("stable code moved into the volatile module")
        verified, report = build(odin, root, "verify", *flags)
        if f"{len(second)-1} verified," not in report:
            raise AssertionError(report)
        for name in second.keys() - changed:
            if verified[name] != second[name]:
                raise AssertionError(name)

    # Exercise global initializers, constant aliases and a polymorphic
    # procedure across a warm relink. The caller must see the new timestamp.
    main.write_text("""package main
import "lib"
import "core:fmt"
main :: proc() {
    assert(lib.read(i64) == lib.state + lib.stable())
    fmt.println(lib.state)
}
""")
    exe = root / "clock.exe"
    stamps = []
    for _ in range(2):
        args = [odin, "build", src, f"-out:{exe}", "-show-timings", f"-incremental:{root / 'clock-cache'}"]
        log = subprocess.check_output(args, stderr=subprocess.STDOUT, text=True)
        stamps.append(int(subprocess.check_output([exe], text=True)))
    if stamps[0] == stamps[1] or ", 1 generated," not in log:
        raise AssertionError((stamps, log))

    # A file-scope condition may leave only a debug constant in this object.
    main.write_text("""package main
when ODIN_COMPILE_TIMESTAMP > 0 { main :: proc() {} }
""")
    regular, _ = build(odin, root, "full", "-debug")
    cached, _ = build(odin, root, "cache", "-debug")
    symbol = b"ODIN_COMPILE_TIMESTAMP"
    if symbol in regular["builtin.obj"] and symbol not in cached.get("builtin$volatile.obj", b""):
        raise AssertionError("lost the timestamp debug constant")


def main(odin):
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        src = root / "src"
        (src / "lib").mkdir(parents=True)
        lib = src / "lib" / "lib.odin"
        lib.write_text("package lib\nanswer :: proc(v: int = 1) -> int {return v + 2}\n")
        (src / "main.odin").write_text("""package main
import "lib"
result: int
main :: proc() {
	result = lib.answer()
}
""")
        check_project_caches(odin, root)
        check_project_caches(odin, root, root / "explicit")
        check_run(odin, root)
        check_reset(odin, root)
        original = compare(odin, root)
        check_flags(odin, root, original)
        compare(odin, root, "-keep-temp-files", generated=len(original))
        lib.write_text(lib.read_text().replace("+ 2", "+ 3"))
        edit = compare(odin, root, generated=1)
        if edit["main.obj"] != original["main.obj"] or edit["lib.obj"] == original["lib.obj"]:
            raise AssertionError("expected only the callee to change")
        lib.write_text(lib.read_text().replace("= 1", "= 5"))
        changed = compare(odin, root)
        if changed["main.obj"] == edit["main.obj"]:
            raise AssertionError("default argument change did not reach the caller")

        entry = cached_main_object(root, changed)
        good = entry.read_bytes()
        bad = good[:-1] + bytes([good[-1] ^ 1])
        entry.write_bytes(bad)
        fresh, _ = build(odin, root, "verify", corrupt=True)
        if fresh != changed or entry.read_bytes() != bad:
            raise AssertionError("verification must emit a full build and preserve the bad entry")
        compare(odin, root, generated=1)
        entry.write_bytes(good[:10])
        compare(odin, root, generated=1)
        entry.unlink()
        compare(odin, root, generated=1)
        compare(odin, root, "-debug")
        compare(odin, root, "-debug", generated=0)

        main_file = src / "main.odin"
        main_file.write_text(main_file.read_text().replace("lib.answer()", "lib.answer() + 1"))
        compare(odin, root, "-debug", generated=1)
        main_file.write_text(main_file.read_text().replace("lib.answer() + 1", "lib.answer()"))

        lib.write_text("""package lib
Box :: struct($T: typeid) {v: T}
apply :: proc(x: Box($T), $n: int) -> int {return int(x.v) + n}
N :: 42
""")
        expr = "lib.apply(lib.Box(int){v = 3}, lib.N) + int(type_info_of(lib.Box(int)).size)"
        main_file.write_text(main_file.read_text().replace("lib.answer()", expr))
        compare(odin, root)
        lib.write_text(lib.read_text().replace("42", "43"))
        compare(odin, root)
        lib.write_text(lib.read_text().replace("v: T", "v: T, b: int"))
        compare(odin, root)

        # A define can change both a nested layout and a polymorphic signature.
        lib.write_text("""package lib
Count :: #config(COUNT, 2)
Box :: struct($T: typeid) {items: [Count]T}
read :: proc(b: Box($T)) -> T {return b.items[Count-1]}
""")
        call = "lib.read(lib.Box(int){}) + size_of(lib.Box(int))"
        main_file.write_text(main_file.read_text().replace(expr, call))
        before = compare(odin, root, "-define:COUNT=2")
        after = compare(odin, root, "-define:COUNT=3")
        if before["main.obj"] == after["main.obj"]:
            raise AssertionError("configured layout did not reach the caller")

        data = lib.parent / "input.txt"
        data.write_text("a")
        lib.write_text('package lib\nData :: #load("input.txt", string)\n')
        main_file.write_text(main_file.read_text().replace(call, "int(lib.Data[0])"))
        first = compare(odin, root)
        data.write_text("b")
        if first["main.obj"] == compare(odin, root)["main.obj"]:
            raise AssertionError("embedded data change did not reach the caller")

        # At -o:size the loop can snapshot the array header only for read-only calls.
        lib.write_text("""package lib
count: int
read :: #force_no_inline proc(x: int) -> int {return x + 1}
""")
        main_file.write_text("""package main
import "lib"
items: [dynamic]int
total: int
sum :: #force_no_inline proc(xs: [dynamic]int) -> (n: int) {
	for x in xs {
		n += lib.read(x)
	}
	return
}
main :: proc() {total = sum(items)}
""")
        first = compare(odin, root, "-o:size")
        lib.write_text(lib.read_text().replace("+ 1", "+ 2"))
        second = compare(odin, root, "-o:size", generated=1)
        lib.write_text(lib.read_text().replace("return x", "count += 1; return x"))
        third = compare(odin, root, "-o:size", retry=True)
        assert compare(odin, root, "-o:size", generated=0) == third
        if first["main.obj"] != second["main.obj"] or second["main.obj"] == third["main.obj"]:
            raise AssertionError("range snapshot did not track the callee's writes")

        # The intermediate procedure stays unchanged. Its effect on the
        # caller depends on a third module that can change independently.
        leaf = src / "leaf"
        leaf.mkdir()
        target = leaf / "leaf.odin"
        target.write_text(lib.read_text().replace("package lib", "package leaf"))
        lib.write_text("""package lib
import "../leaf"
read :: #force_no_inline proc(x: int) -> int {return leaf.read(x)}
""")
        writing = compare(odin, root, "-o:size")
        target.write_text(target.read_text().replace("count += 1; ", ""))
        reading = compare(odin, root, "-o:size")
        if writing["main.obj"] == reading["main.obj"]:
            raise AssertionError("missed a transitive change in a callee's writes")

        check_inlining(odin, root)
        check_forced_imports(odin, root)
        check_selective_imports(odin, root)
        check_loop_import_limits(odin, root)
        check_runtime_checks(odin, root)
        check_literal_dependencies(odin, root)
        check_instances(odin, root)
        check_partition_boundaries(odin, root)
        check_lexical_scopes(odin, root)
        check_local_symbols(odin, root)
        check_shared_statics(odin, root)
        check_codeview_checksums(odin, root)
        check_source_locations(odin, root)
        check_debug_types(odin, root)
        check_debug_type_replay(odin, root)
        check_debug_typeid(odin, root)
        check_elf_debugger(odin)
        check_glibc_versions(odin)
        check_darwin(odin)
        check_manifest(odin, root)
        check_loads(odin, root)
        check_link(odin, root)
        check_volatile(odin, root)
        check_private_procedures(odin, root)
        check_runtime_locations(odin, root)
        check_default_arguments(odin, root)
        check_profile_independence(odin, root)
        check_procedure_profile(odin, root)
        check_shadow_overlays(odin, root)
        check_helper_names(odin)
        check_literal_names(odin)
        check_overlay_reuse(odin)
        check_overlay_links(odin)


if __name__ == "__main__":
    main(sys.argv[1])
