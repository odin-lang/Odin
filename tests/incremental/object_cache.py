"""Cache keys, project isolation, cleanup and manifest compatibility."""

import concurrent.futures
import re
import struct
import subprocess
import sys

from object_build import (
    build, check_reuse, compare, compiler_output, edit, project_cache, read_procedure_profile,
)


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
        assert f"Object cache: {len(original)} reused, 0 generated," in log, (args, log)
        full, _ = build(odin, root, "diagnostic", *args)
        assert cached == full == original, ("flag changed object bytes", args)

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
        assert "Object cache: 0 reused," in log and cached == full, (argv0, args, log)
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
        log = compiler_output(args, timeout=90)
        if not concurrent_build or cache:
            assert int(subprocess.check_output([exe], timeout=10)) == value
        return log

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
    cold = compiler_output([odin, "run", src, *flags, "--", "-incremental"])
    assert cold.strip() == "-incremental" and not exe.exists(), cold
    project_cache(cache)
    warm = compiler_output([odin, "run", *flags, "-show-timings", src, "--", "second argument"])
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
        return compiler_output(cached)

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
                assert length == 0 or length >= 2
            pos += 1 + length
    assert pos == len(words)


def check_manifest(odin, root):
    src = root / "src"
    alpha = src / "alpha"
    alpha.mkdir()
    extra = alpha / "alpha.odin"
    extra.write_text("package alpha\nvalue :: proc() -> int {return 2}\n")

    state = src / "state"
    state.mkdir()
    (state / "state.odin").write_text("package state\nx: int\n")
    lib = src / "lib/lib.odin"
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
    first = edit(odin, root, main, source, "-debug")
    check_manifest_layout((project_cache(root / "cache") / "manifest.odinc").read_bytes())
    added = edit(odin, root, main, extended, "-debug", generated=2)
    compare(odin, root, "-debug", generated=0)
    restored = edit(odin, root, main, source, "-debug", generated=1)
    assert restored == first and len(added) == len(first) + 1, "module removal changed the original objects"

    # A removed module can be the only consumer of a shared debug record.
    extra.write_text("package alpha\nvalue :: proc() -> int {a: [][7]i16; return len(a)}\n")
    edit(odin, root, main, extended, "-debug")
    assert edit(odin, root, main, source, "-debug") == first, "stale shared debug type from a removed module"


def check_profile_independence(odin, root):
    flag = "-internal-profile-procedures"
    main = root / "src/main.odin"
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
    main = root / "src/main.odin"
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
