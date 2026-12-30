"""Run from an x64 MSVC developer prompt with python tests/incremental/fallback.py.

Inject broken checker metadata into a temporary compiler. Valid Odin input cannot
reliably trigger these failures, and the normal compiler has no fault switches.
"""

import os
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from unittest.mock import patch

from object_build import build, check_retry, check_reuse, compare, project_cache
from object_cache import check_manifest_layout
from object_platforms import OBJC_COUNTER


def instrument(src):
    def replace(file, anchor, replacement):
        path = src / file
        text = path.read_text(encoding="utf-8")
        assert text.count(anchor) == 1, anchor
        path.write_text(text.replace(anchor, replacement), encoding="utf-8")

    replace("fingerprint.cpp", "struct FingerprintSource {", """
gb_internal bool fp_fault(char const *name) {
    static char const *fault = gb_get_env("ODIN_TEST_FAULT", heap_allocator());
    return fault != nullptr && strcmp(fault, name) == 0;
}

struct FingerprintSource {""")
    replace("fingerprint.cpp", "Token last  = ast_end_token(node);", """
    Token last = ast_end_token(node);
    if (fp_fault("file"))  { last.pos.file_id = 0; }
    if (fp_fault("range")) { last.pos.offset = I32_MAX; }
""")
    replace("fingerprint.cpp", "if (b == nullptr || b == t_invalid || b->kind == Type_Invalid)", """
    if (fp_fault("base") && t == t_u8) { b = nullptr; }
    if (b == nullptr || b == t_invalid || b->kind == Type_Invalid)""")
    replace("fingerprint.cpp", "if (b->Struct.soa_kind != StructSoa_None)", """
            if (fp_fault("nested") && field->token.string == "inner_probe") {
                fp_add(&h, fp_layout(t_invalid));
                continue;
            }
            if (b->Struct.soa_kind != StructSoa_None)""")
    replace("fingerprint.cpp", "fp_position(&locations, e->token.pos);", """
        if (fp_fault("poly") && e->token.string == "identity") { fp_layout(nullptr); }
        fp_position(&locations, e->token.pos);""")
    worker = "gb_internal WORKER_TASK_PROC(lb_generate_queued_procedures_worker_proc) {\n"
    worker += "\tlbModule *m = cast(lbModule *)data;\n\ttype_observer = m->type_observer;"
    replace("llvm_backend.cpp", worker, worker + """
    if ((fp_fault("lower") && m->gen->active_modules.count < m->gen->all_modules.count) ||
        (fp_fault("overlay") && m->overlay_source != nullptr) ||
        (fp_fault("retry") && m->gen->previous != nullptr && m->gen->cache != nullptr)) {
        type_observe(t_invalid);
    }
""")
    # Force an intact patch from a different edit to be treated as a hit.
    key = "patch[0] != key.hash"
    replace("llvm_backend_overlay.cpp", key, f'({key} && !fp_fault("stale-patch"))')

    # Change the writer before checksumming, so the normal reader must validate
    # the table itself and map every module's lists by name.
    replace("llvm_backend_cache.cpp", "for (String name : lb_cache_dependency_names) {", """
    for (int i = 0; i < lbCache_COUNT; i++) {
        String name = lb_cache_dependency_names[fp_fault("reverse") ? lbCache_COUNT-1-i : i];
        if (fp_fault("duplicate") && name == "Types") { name = str_lit("Roots"); }""")
    replace("llvm_backend_cache.cpp", "gb_memcopy(words->data, &header, gb_size_of(header));", """
    if (fp_fault("unknown")) { header.names[1] = '?'; }
    if (fp_fault("empty"))   { header.names[0] = 0; }
    if (fp_fault("length"))  { header.names[0] = 255; }
    if (fp_fault("missing")) { header.dependency_count--; }
    if (fp_fault("extra"))   { header.dependency_count++; }
    gb_memcopy(words->data, &header, gb_size_of(header));""")
    replace("llvm_backend_cache.cpp", "for (auto &list : r->deps) {", """
        for (int i = 0; i < lbCache_COUNT; i++) {
            auto &list = r->deps[fp_fault("reverse") ? lbCache_COUNT-1-i : i];""")
    replace("llvm_backend_cache.cpp", "lb_cache_collect_inputs(gen->info, &inputs);", """
    lb_cache_collect_inputs(gen->info, &inputs);
    if (fp_fault("lookup")) { fp_layout(t_invalid); }""")
    replace("llvm_backend_cache.cpp", "auto &objc = r->deps[lbCache_ObjC];", """
        auto &objc = r->deps[lbCache_ObjC];
        if (objc.count >= 3 && fp_fault("objc-request")) { objc[2] ^= 1; }
        if (objc.count >= 2 && fp_fault("objc-malformed")) { objc[1] = U64_MAX; }
        if (objc.count >= 2 && fp_fault("objc-ivar")) { objc[0] = lbObjCRequest_Ivar; }""")
    replace("llvm_backend_cache.cpp", "if (before.entries.count != after.entries.count) {", """
    if (fp_fault("objc-startup")) { return true; }
    if (before.entries.count != after.entries.count) {""")
    # Force each late dependency check independently, keeping the normal invalidation path.
    for fault, condition in [
        ("linkage", "lb_cache_bytes(names) != lb_cache_bytes(old)"),
        ("calls", "!lb_cache_queries_match(r, fp->previous)"),
        ("load", "live != (fp->previous.object != 0)"),
        ("views", "lb_cache_bytes(fp->current.deps[lbCache_Views]) != lb_cache_bytes(fp->previous.deps[lbCache_Views])"),
        ("types", "gen->removed_debug_types.count != 0"),
        ("types", "lb_cache_union_changed(gen, lbCache_Types, gen->removed_debug_types)"),
    ]:
        replace("llvm_backend_cache.cpp", condition, f'(fp_fault("{fault}") || {condition})')
    glibc = "lb_cache_union_changed(gen, lbCache_GlibcDefinitions)"
    replace("llvm_backend.cpp", glibc, f'(fp_fault("glibc") || {glibc})')

    # Request a retry after partial IR, then fail fingerprinting in the worker above.
    check = "gb_internal bool lb_cache_check_fingerprints(lbGenerator *gen) {"
    replace("llvm_backend_cache.cpp", check, check + """
    if (fp_fault("stuck") || (fp_fault("retry") && gen->previous == nullptr)) {
        gen->retry = true;
        return false;
    }""")
    replace("llvm_backend.cpp", "lb_cache_check_shared(gen);", """
            lb_cache_check_shared(gen);
            if (fp_fault("objc-retry") && gen->previous == nullptr) {
                gb_printf_err("Retrying Objective-C startup\\n");
                gen->retry = true;
            }""")


SOURCE = """package main
import "core:os"
Outer :: struct {inner_probe: struct {n: int}}
identity :: proc(x: $T) -> T {return x}
a :: #force_no_inline proc(x: int) -> int {return x + 1}
b :: #force_no_inline proc(x: int) -> int {return x + 2}
main :: proc() {
    x: Outer
    x.inner_probe.n = identity(10)
    os.exit(a(x.inner_probe.n) + b(10))
}
"""


def check(odin, root, overlays, debug):
    main = root / "main.odin"
    cache = root / "cache"
    flags = ["-debug"] if debug else []

    def build(directory, fault=""):
        with tempfile.TemporaryDirectory(dir=root) as tmp:
            out = Path(tmp) / "app.exe" if overlays else Path(tmp)
            mode = "-o:none" if overlays else "-build-mode:obj"
            args = [odin, "build", main, "-file", mode, f"-out:{out}", "-show-debug-messages",
                    f"-incremental:{directory}", *flags]
            p = subprocess.run(args, env=dict(os.environ, ODIN_TEST_FAULT=fault),
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            if fault == "stuck":
                assert p.returncode != 0, p.stdout
                assert p.stdout.count("[Section] Object Cache Lookup") == 2, p.stdout
                return None, p.stdout
            assert p.returncode == 0, (fault, p.stdout)
            if fault:
                assert "Object cache disabled:" in p.stdout and "Object cache:" not in p.stdout, (fault, p.stdout)
                assert re.search(r"LLVM modules: 0 skipped, [1-9]", p.stdout), p.stdout
            if overlays:
                return subprocess.run([out]).returncode, p.stdout
            objects = {f.name: f.read_bytes() for f in out.glob("*.obj")}
            assert objects, p.stdout
            return objects, p.stdout

    main.write_text(SOURCE)
    baseline, _ = build(cache)
    main.write_text(SOURCE.replace("+ 1", "+ 4"))
    expected, log = build(root / "full")
    assert "Object cache: 0 reused," in log and expected != baseline
    if overlays:
        assert expected == 26
        _, log = build(cache)
        assert "Overlay reuse: 1 generated" in log, log
        main.write_text(SOURCE.replace("+ 1", "+ 5"))
        expected, _ = build(root / "next")
        assert expected == 27

    manifest, = cache.glob("*/manifest.odinc")
    snapshot = manifest.read_bytes()
    if overlays:
        # Verification cannot fall back to an unchecked link.
        args = [odin, "build", main, "-file", "-o:none", f"-out:{root / 'app.exe'}",
                f"-verify-incremental:{cache}", *flags]
        p = subprocess.run(args, env=dict(os.environ, ODIN_TEST_FAULT="stale-patch"),
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        assert p.returncode != 0 and "Cached overlay mismatch" in p.stdout, p.stdout
        assert manifest.read_bytes() == snapshot
        for fault in ("file", "lookup"):
            p = subprocess.run(args, env=dict(os.environ, ODIN_TEST_FAULT=fault),
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
            assert p.returncode == 1 and "Cannot verify fingerprints:" in p.stdout, p.stdout
            assert manifest.read_bytes() == snapshot

    # A second retry request must fail without publishing a new snapshot.
    build(cache, "stuck")
    assert manifest.read_bytes() == snapshot
    faults = ["file", "range", "base", "nested", "poly", "lookup", "retry"]
    faults.append("overlay" if overlays else "lower")
    for fault in faults:
        result, log = build(cache, fault)
        attempts = 2 if fault in ("lower", "retry", "overlay") else 1
        assert log.count("[Section] Object Cache Lookup") == attempts, (fault, log)
        assert result == expected and manifest.read_bytes() == snapshot, (fault, log)

    main.write_text(SOURCE.replace("+ 1", "+ 4") if overlays else SOURCE)
    result, log = build(cache)
    assert re.search(r"LLVM modules: [1-9]\d* skipped, 0 generated", log), log
    if overlays:
        assert result == 26 and "1 cached" in log, log
    else:
        assert result == baseline
    print("Passed", faults, "overlays" if overlays else "objects", flags)


def check_invalidations(odin, tmp):
    for fault in ("linkage", "calls", "load", "views", "types", "glibc"):
        root = tmp / fault
        src = root / "src"
        (src / "lib").mkdir(parents=True)
        (src / "payload.bin").write_bytes(bytes(1024 * 1024))
        (src / "main.odin").write_text("""package main
import "lib"
data: []byte
result: int
main :: proc() {data = #load("payload.bin"); result = lib.read()}
""")
        lib = src / "lib/lib.odin"
        source = "package lib\nread :: #force_no_inline proc() -> int {return 1}\n"
        flags = ["-debug"]
        if fault == "glibc":
            flags += ["-target:linux_amd64", "-minimum-glibc-version:2.17"]
        lib.write_text(source)
        baseline, _ = build(odin, root, "cache", *flags)
        lib.write_text(source.replace("return 1", "return 2"))
        with patch.dict(os.environ, ODIN_TEST_FAULT=fault):
            result, log = build(odin, root, "cache", "-thread-count:8", *flags)
        check_retry(log, len(result))
        assert result != baseline, fault
        # Check the new snapshot against both a fresh build and verification mode.
        assert compare(odin, root, *flags, generated=0) == result
        print("Passed forced invalidation", fault)


def check_dependency_table(odin, root):
    src = root / "src"
    (src / "lib").mkdir(parents=True)
    lib = src / "lib/lib.odin"
    lib.write_text("package lib\nstep :: #force_inline proc(x: int) -> int {return x + 1}\n")
    (src / "main.odin").write_text('package main\nimport "lib"\ntotal: int\nmain :: proc() {total = lib.step(42)}\n')
    flags = ("-o:speed", "-debug")
    full, _ = build(odin, root, "diagnostic", *flags)
    for fault in ("unknown", "duplicate", "empty", "length", "missing", "extra", "reverse"):
        cache = root / ("cache" if fault == "reverse" else fault)
        with patch.dict(os.environ, ODIN_TEST_FAULT=fault):
            build(odin, root, "cache", *flags, cache=cache)
        manifest = project_cache(cache) / "manifest.odinc"
        snapshot = manifest.read_bytes()
        result, log = build(odin, root, "cache", *flags, cache=cache)
        assert result == full, (fault, log)
        if fault == "reverse":
            check_manifest_layout(snapshot)
            check_reuse(log)
        else:
            assert "Object cache: 0 reused," in log and manifest.read_bytes() != snapshot, (fault, log)

    # An imported body in a reordered snapshot must still invalidate its caller.
    lib.write_text(lib.read_text().replace("+ 1", "+ 2"))
    changed = compare(odin, root, *flags)
    assert changed["main.obj"] != full["main.obj"]
    print("Passed reordered and incompatible ODNC dependency tables")


def check_objc_misses(odin, root):
    src = root / "src"
    (src / "lib").mkdir(parents=True)
    (src / "main.odin").write_text('package main\nimport "lib"\nmain :: proc() {lib.use()}\n')
    lib = src / "lib/lib.odin"
    source = 'package lib\nimport "base:intrinsics"\nuse :: proc() {_ = intrinsics.objc_find_selector("alpha")}\n'
    lib.write_text(source)
    target = "-target:darwin_arm64"
    build(odin, root, "verify", target)
    manifest = project_cache(root / "cache") / "manifest.odinc"
    saved = manifest.read_bytes()

    # A valid but stale request must fail even if the caller's object is identical.
    for fault, message in [("objc-request", "Objective-C request mismatch in 'lib'"),
                           ("objc-startup", "Object cache mismatch in 'builtin'")]:
        if fault == "objc-startup":
            lib.write_text(source.replace("alpha", "omega"))
        with patch.dict(os.environ, ODIN_TEST_FAULT=fault):
            try:
                build(odin, root, "verify", target)
            except AssertionError as error:
                assert message in str(error), error
            else:
                raise AssertionError(f"accepted {fault}")
        assert manifest.read_bytes() == saved

    with patch.dict(os.environ, ODIN_TEST_FAULT="objc-malformed"):
        rebuilt, log = build(odin, root, "verify", target)
    full, _ = build(odin, root, "diagnostic", target)
    assert rebuilt == full and ", 0 verified," in log, log
    # Force startup to consume a cached ivar request whose class cannot be resolved.
    entry, = manifest.parent.glob("object-builtin-*.o")
    entry.unlink()
    with patch.dict(os.environ, ODIN_TEST_FAULT="objc-ivar"):
        rebuilt, log = build(odin, root, "cache", target)
    check_retry(log, len(full))
    assert rebuilt == full, log
    warm, log = build(odin, root, "cache", target)
    assert warm == full and "0 generated," in log, log
    print("Passed Objective-C stale requests, stale startup, malformed metadata and unresolved ivars")


def check_objc_retry(odin, root):
    src = root / "src"
    src.mkdir()
    (src / "main.odin").write_text("package main\n" + OBJC_COUNTER + "main :: proc() {}\n")
    for arch in ("amd64", "arm64"):
        for debug in [(), ("-debug",)]:
            flags = [f"-target:darwin_{arch}", *debug]
            full, _ = build(odin, root, "diagnostic", "-thread-count:1", *flags)
            assert b"objc_method::Counter::-read" in full["builtin.obj"]
            with patch.dict(os.environ, ODIN_TEST_FAULT="objc-retry"):
                retry, log = build(odin, root, "cache", "-thread-count:8", *flags)
            assert "Retrying Objective-C startup" in log, log
            check_retry(log, len(full))
            assert retry == full, [k for k in retry.keys() | full.keys() if retry.get(k) != full.get(k)]
            print("Passed Objective-C retry", flags)


def run(odin):
    os.environ.update(ODIN_ROOT=str(Path.cwd()), PATH=str(Path.cwd()) + os.pathsep + os.environ["PATH"])
    with tempfile.TemporaryDirectory() as tmp:
        check_invalidations(odin, Path(tmp))
    with tempfile.TemporaryDirectory() as tmp:
        check_dependency_table(odin, Path(tmp))
    with tempfile.TemporaryDirectory() as tmp:
        check_objc_retry(odin, Path(tmp))
    with tempfile.TemporaryDirectory() as tmp:
        check_objc_misses(odin, Path(tmp))
    for overlays in (False, True):
        for debug in (False, True):
            with tempfile.TemporaryDirectory() as tmp:
                check(odin, Path(tmp), overlays, debug)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        src = Path(tmp) / "src"
        shutil.copytree("src", src)
        instrument(src)
        subprocess.run(["cl", "/nologo", "/Isrc", "/TP", "/utf-8", "/O2", "/MT", "/DNDEBUG",
                        '/DODIN_VERSION_RAW="fallback-test"', "src/main.cpp", "src/libtommath.cpp",
                        "/link", "kernel32.lib", "Synchronization.lib", Path.cwd() / "bin/llvm/windows/LLVM-C.lib",
                        "/OUT:odin.exe"], cwd=tmp, check=True)
        run(Path(tmp) / "odin.exe")
