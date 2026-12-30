"""Build small Odin projects and compare their complete sets of objects."""

import re
import subprocess
import tempfile
from contextlib import contextmanager
from pathlib import Path

if not __debug__:
    raise RuntimeError("Incremental tests require Python assertions")

DEBUG_MODES = ((), ("-debug",))


@contextmanager
def temporary_root(parent=None):
    with tempfile.TemporaryDirectory(dir=parent) as directory:
        yield Path(directory)


def source_files(root):
    return root / "src/main.odin", root / "src/lib/lib.odin"


def lib_caller(body, declarations=""):
    """Keep line breaks in the body for tests that move source locations."""
    decls = declarations + "\n" if declarations else ""
    return f'package main\nimport "lib"\n{decls}main :: proc() {{{body}}}\n'


def lib_result(expr, name="result"):
    return lib_caller(f"{name} = {expr}", f"{name}: int")


def compiler_output(args, *, expect_error=None, **options):
    p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, **options)
    if expect_error is None:
        assert p.returncode == 0, p.stdout
    else:
        assert p.returncode != 0 and expect_error in p.stdout, p.stdout
    return p.stdout


def build(odin, root, mode, *flags, corrupt=False, argv0=None, cache=None):
    cache = cache or root / "cache"
    with temporary_root(root) as out:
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
        log = compiler_output(args, executable=odin, expect_error="Corrupt object cache entry" if corrupt else None)
        objects = {f.name: f.read_bytes() for f in out.glob("*.obj")}
        assert objects, log
        if "-keep-temp-files" in flags:
            assert len(list(out.glob("*.ll"))) == len(objects), "expected IR for every object"
        return objects, log


def project_cache(root):
    manifest, = root.glob("*/manifest.odinc")
    return manifest.parent


def cached_main_object(root, objects):
    return next(p for p in project_cache(root / "cache").glob("object-main-*.obj")
                if p.read_bytes() == objects["main.obj"])


def check_reuse(log, patched=0):
    assert re.search(r"LLVM modules: \d+ skipped, 0 generated", log), log
    match = re.search(r"CodeView checksums: (\d+) patched", log)
    assert (int(match[1]) if match else 0) == patched, log


def check_retry(log, count):
    assert log.count("[Section] Object Cache Lookup") == 2, log
    assert "LLVM modules: 0 skipped," in log, log
    assert f"Object cache: 0 reused, {count} generated," in log, log


def changed_objects(a, b):
    return {k for k in a.keys() | b.keys() if a.get(k) != b.get(k)}


def compare_builds(odin, root, *flags, verify_cache=None):
    """Run reuse, fresh emission and verification with different worker counts."""
    cached, msg = build(odin, root, "cache", "-thread-count:8", *flags)
    # Diagnostics force fresh emission with the same incremental module partition.
    full, _ = build(odin, root, "diagnostic", "-thread-count:1", *flags)
    verified, report = build(odin, root, "verify", "-thread-count:4",
                             "-internal-shuffle-global-entities:1879", *flags, cache=verify_cache)
    assert cached == full, changed_objects(cached, full)
    assert verified == full, changed_objects(verified, full)
    return full, msg, report


def compare(odin, root, *flags, generated=None, retry=False):
    full, msg, report = compare_builds(odin, root, *flags)
    count = len(full)
    match = re.search(r"Object cache: (\d+) reused, (\d+) generated", msg)
    assert match and sum(map(int, match.groups())) == count, msg
    assert ", 0 IR changes," in msg, msg
    if retry:
        check_retry(msg, count)
    if generated == 0:
        check_reuse(msg)
    if generated is not None:
        assert int(match[2]) == generated, msg
    assert f"0 reused, {count} generated, {count} verified," in report, report
    print(match[0])
    # Every completed snapshot should own exactly its current objects.
    entries = project_cache(root / "cache").glob("object-*")
    assert sorted(p.read_bytes() for p in entries) == sorted(full.values())
    return full


def edit(odin, root, path, text, *flags, generated=None):
    path.write_text(text)
    return compare(odin, root, *flags, generated=generated)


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
