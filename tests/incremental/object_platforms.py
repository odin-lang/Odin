"""Darwin startup, glibc symbol versions and ELF debugger scripts."""

import os
import re
import shutil
import subprocess
import sys
from pathlib import Path
from unittest.mock import patch

from object_build import (
    DEBUG_MODES, build, changed_objects, check_retry, check_reuse, compare, compare_builds, edit,
    project_cache, temporary_root,
)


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

    with temporary_root() as root:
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


def check_darwin(odin):
    for arch in ("amd64", "arm64"):
        for debug in DEBUG_MODES:
            with temporary_root() as root:
                flags = [f"-target:darwin_{arch}", *debug]
                lib = root / "src/lib/value.odin"
                lib.parent.mkdir(parents=True)
                (root / "src/main.odin").write_text('package main\nimport "lib"\nmain :: proc() {_ = lib.value()}\n')
                header = 'package lib\nimport "base:intrinsics"\n'
                value = "value :: proc() -> i32 {return 2}\n"

                original = edit(odin, root, lib, header + value.replace("return 2", "return 1"), *flags)
                assert compare(odin, root, *flags, generated=0) == original
                edited = edit(odin, root, lib, header + value, *flags, generated=1)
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
        full, log, report = compare_builds(odin, root, *flags, verify_cache=root / "shadow")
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
    for text in (counter.replace('objc_selector="NSObject"', 'objc_selector="fetch"'),
                 counter.replace("ctx: runtime.Context", "ctx: runtime.Context, extra: int"),
                 counter.replace("provider ::", "other ::").replace("=provider)", "=other)"),
                 counter.replace("-> i32", "-> f32")):
        assert check(text)["builtin.obj"] != original["builtin.obj"]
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
    plain = edit(odin, root, main, "package main\nmain :: proc() {}\n", *flags)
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
    for flags in DEBUG_MODES:
        with temporary_root() as root:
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
                assert cached == full, changed_objects(cached, full)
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

            for version in ("2.17", "2.34"):
                check(version)
                check(version, generated=0)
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
    with temporary_root() as root, patch.dict(os.environ):
        odin_root = Path(os.environ.get("ODIN_ROOT", Path(odin).resolve().parent))
        shutil.copytree(odin_root / "base", root / "base")
        for name in ("core", "vendor", "shared", "src"):
            (root / name).mkdir()
        os.environ["ODIN_ROOT"] = str(root)
        (root / "src/main.odin").write_text("package main\nmain :: proc() {}\n")
        script = root / "base/runtime/odin_debugger.py"
        script.unlink(missing_ok=True)
        original = compare(odin, root, *flags)
        assert b".debug_gdb_scripts" not in original["builtin.obj"], "embedded a missing GDB script"

        # Same length so a content change cannot be detected by file size alone.
        for contents in (b"# debugger A\n", b"# debugger B\n"):
            script.write_bytes(contents)
            edited = compare(odin, root, *flags, generated=1)
            assert b"odin_debugger.py\n" + contents in edited["builtin.obj"], "stale embedded GDB script"
            compare(odin, root, *flags, generated=0)

        script.unlink()
        assert compare(odin, root, *flags, generated=1) == original, "removing the GDB script left stale objects"
