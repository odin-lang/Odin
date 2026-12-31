"""Selective IR generation, object overlays and linked image verification."""

import hashlib
import os
import re
import subprocess
import sys
from pathlib import Path

from object_build import DEBUG_MODES, build, check_reuse, compiler_output, project_cache


def check_overlay_reuse(odin, root, flags):
    source = """package main
import "core:os"
a :: #force_no_inline proc(x: int) -> int {return x + 1}
b :: #force_no_inline proc(x: int) -> int {return x + 2}
c :: #force_no_inline proc(x: int) -> int {return x + 3}
main :: proc() {os.exit(a(10) + b(10) + c(10))}
"""
    main = root / "main.odin"
    exe = root / "app.exe"
    args = [odin, "build", main, "-file", f"-out:{exe}", *flags]

    verify = [*args, f"-verify-incremental:{root / 'cache'}"]

    def check(text, expected, generated=0, cached=0):
        main.write_text(text)
        log = compiler_output([*args, f"-incremental:{root / 'cache'}",
                               "-show-timings", "-show-system-calls"])
        assert log.count("/OPT:NOICF") == 1, log
        if generated or cached:
            assert f"Overlay reuse: {generated} generated, {cached} cached, 0 fallback" in log, log
            assert re.search(r"LLVM modules: \d+ skipped, 0 generated", log), log
        else:
            assert not re.search(r"Overlay reuse: [1-9]|[1-9]\d* cached,", log), log
        assert subprocess.run([exe]).returncode == expected, log
        subprocess.run(args, check=True)
        assert subprocess.run([exe]).returncode == expected

    check(source, 36)
    cache = project_cache(root / "cache")
    initial = set(cache.glob("*.obj"))
    changed = source.replace("+ 1", "+ 4")
    check(changed, 39, generated=1)
    log = compiler_output(verify)
    assert "Overlay links: 1 modules, 0 fallback, 1 patched" in log, log
    assert subprocess.run([exe]).returncode == 39
    check(changed, 39, cached=1)
    current = set(cache.glob("*.obj"))
    assert len(current) == len(initial) + 1
    if flags:
        digest = hashlib.md5(main.read_bytes()).digest()
        assert all(digest in p.read_bytes() for p in current - initial)

    # Identify the delta by its contents. The baseline defines main.
    patch, = [p for p in current - initial if b"main::main" not in p.read_bytes()]
    snapshot = (cache / "manifest.odinc").read_bytes()
    patch.write_bytes(b"damaged")
    compiler_output(verify, expect_error="Corrupt overlay cache entry")
    assert (cache / "manifest.odinc").read_bytes() == snapshot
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

    # The anonymous callback in a constant record is a weak COMDAT in
    # both objects. Editing the caller can retain either identical copy.
    callbacks = source.replace("return x + 1", "return ops.shift(x) + 2").replace("a ::", """
Ops :: struct {shift: proc(x: int) -> int}
ops :: Ops {shift = proc(x: int) -> int {return x + 1}}
a ::""")
    check(callbacks, 38)
    changed = callbacks.replace("ops.shift(x) + 2", "ops.shift(x) + 4")
    check(changed, 40, generated=1)
    log = compiler_output(verify)
    assert "Overlay links: 1 modules" in log, log
    check(changed, 40, cached=1)
    check(changed.replace("return x + 1", "return x + 5"), 44)

    # Changing a writer's effects must invalidate any read-only answers.
    writer = source.replace("a ::", "counter: int\na ::")
    check(writer.replace("return x + 1", "counter = x; return counter + 1"), 36)
    check(writer.replace("return x + 1", "return x + 7"), 42)

    # A different procedure in this module is an external declaration in
    # the selective patch. Its interface and concrete layouts must survive reuse.
    local = source.replace("a ::", "extra :: #force_no_inline proc() -> int {return 1}\na ::")
    local = local.replace("x + 1", "x + extra()")
    check(local, 36)
    edit = local.replace("x + extra()", "x + extra() + 2")
    check(edit, 38, generated=1)
    log = compiler_output(verify)
    assert "Overlay links: 1 modules" in log, log
    check(edit, 38, cached=1)
    check(edit.replace("return 1", "return 4"), 41, generated=1)


def check_overlay_links(odin, root, flags):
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
    main = root / "main.odin"
    exe = root / "normal.exe"
    args = [odin, "build", main, "-file", f"-out:{exe}", "-keep-temp-files",
            f"-verify-incremental:{root / 'cache'}", "-internal-verify-overlay-links", *flags]

    def check(text, expected, patched=0, fallback=0, static=None, lowered_bodies=None, flag=None):
        main.write_text(text)
        env = dict(os.environ, TEMP=str(root), TMP=str(root))
        log = compiler_output([*args, flag] if flag else args, env=env)
        modules = 1 if patched else 0
        summary = f"Overlay links: {modules} modules, {fallback} fallback, {patched} patched,"
        assert summary in log, log
        ir = re.search(r"Selective IR: (\d+) modules, (\d+) lowered, (\d+) full bodies", log)
        assert ir, log
        if patched:
            count, lowered, full = map(int, ir.groups())
            assert count == 1 and 0 < lowered <= full, log
            if lowered_bodies is not None:
                assert lowered == lowered_bodies < full, log
        assert subprocess.run([exe]).returncode == expected
        images = re.findall(r"Linked image (\w+): (\d+) code sections, (\d+) relocations, (\d+) unwind records", log)
        if not patched:
            assert not images, log
            return

        assert [row[0] for row in images] == ["reference", "overlay"], log
        assert all(int(n) > 0 for row in images for n in row[1:]), log
        folder = Path(re.search(r"Temporary files kept in (.*)", log)[1].strip())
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
    check(source.replace("+ 1", "+ 5"), 40, patched=1, lowered_bodies=1, flag="-internal-profile-procedures")
    assert b"\nS\t" in (cache / "procedures.tsv").read_bytes()
    # The changed module replaces its ordinary object but keeps its baseline.
    current = set(cache.glob("object-*.obj"))
    replaced, = original - current
    module = replaced.stem.rsplit("-", 1)[0]
    baseline, = [p for p in original & current if p.stem.rsplit("-", 1)[0] == module]
    for a, b, patched in [(5, 2, 0), (5, 6, 4), (1, 6, 3), (1, 2, 0)]:
        check(source.replace("+ 1", f"+ {a}").replace("+ 2", f"+ {b}"), 33 + a + b,
              patched, lowered_bodies=patched, flag="-internal-verify-overlays")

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
    for old, new, expected, patched in [("+ 3", "+ 4", 11, 1), ("+ 1", "+ 5", 18, 2)]:
        check(inline.replace(old, new), expected, patched=patched, lowered_bodies=3)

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
    # The first module to hash a pointer to Type_Info.variant depends on worker order.
    check(copies, 24, flag="-thread-count:1")
    manifest = cache / "manifest.odinc"
    before = manifest.read_bytes()
    for threads in (2, 4, 8):
        check(copies, 24, flag=f"-thread-count:{threads}")
        assert manifest.read_bytes() == before, threads

    changed = copies.replace("+ 1", "+ 2")
    check(changed, 25, patched=1, lowered_bodies=1, flag="-thread-count:1")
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
    for old, new, expected, patched in [
        ("y + 2", "y + 5", 166, 8),
        ("T(K)", "T(K+1)", 164, 8),
        ("nested(x, 4)", "nested(x, 5)", 162, 0),  # Different concrete instantiations.
    ]:
        check(groups.replace(old, new), expected, patched=patched)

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
    for old, new, expected in [("apple", "cranberry", 197), ("berry", "fig", 199)]:
        check(packed.replace(old, new), expected, patched=1)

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
    for old, new, expected in [
        ("x+1", "x+2", 140),
        ("constant_A", "constant_C", 141),
        ("2.5", "4.5", 143),
    ]:
        check(literals.replace(old, new), expected, patched=1)
    data.write_bytes(b"ZBC")
    check(literals, 164, patched=1)
    data.write_bytes(b"ABC")
    extra = literals.replace('s := "constant_A"', 't := "new"; s := "constant_A"')
    check(extra.replace("return int(s[x])", "return int(s[x]) + int(t[x%3])", 1), 249, patched=1)


def check_shadow_overlays(odin, root):
    if sys.platform != "win32":
        return
    main = root / "src/main.odin"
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

    for flags in DEBUG_MODES:
        cold = plan(source, *flags)
        assert set(cold.values()) == {"module"}
        # A stronger diagnostic wins in either order, without changing the cache.
        shadow = "-internal-shadow-overlays"
        objects = "-internal-verify-overlays"
        manifest = project_cache(root / "cache") / "manifest.odinc"
        snapshot = manifest.read_bytes()
        for modes in [(shadow,), (shadow, objects), (objects, shadow)]:
            _, log = build(odin, root, "verify", *modes, *flags)
            assert "Shadow overlays:" in log and ("Overlay objects:" in log) == (objects in modes), log
            assert manifest.read_bytes() == snapshot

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
        damaged = bytearray(manifest.read_bytes())
        damaged[-1] ^= 1
        manifest.write_bytes(damaged)
        assert set(plan(source, *flags).values()) == {"module"}
        _, log = build(odin, root, "cache", *flags)
        check_reuse(log)
