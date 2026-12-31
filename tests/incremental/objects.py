"""Run the incremental object tests against an Odin compiler passed as argv[1]."""

import re
import subprocess
import sys

import object_cache as cache
import object_debug as debug
import object_inlining as inlining
import object_overlays as overlays
import object_platforms as platforms
import object_symbols as symbols
from object_build import (
    DEBUG_MODES, build, cached_main_object, changed_objects, compare, compiler_output, edit,
    lib_caller, lib_result, project_cache, source_files, temporary_root,
)


def check_basic_edits(odin, root):
    main, lib = source_files(root)
    lib.parent.mkdir(parents=True)
    lib.write_text("package lib\nanswer :: proc(v: int = 1) -> int {return v + 2}\n")
    main.write_text(lib_caller("""
	result = lib.answer()
""", "result: int"))
    cache.check_project_caches(odin, root)
    cache.check_project_caches(odin, root, root / "explicit")
    cache.check_run(odin, root)
    cache.check_reset(odin, root)
    original = compare(odin, root)
    cache.check_flags(odin, root, original)
    compare(odin, root, "-keep-temp-files", generated=len(original))
    body = edit(odin, root, lib, lib.read_text().replace("+ 2", "+ 3"), generated=1)
    assert body["main.obj"] == original["main.obj"] and body["lib.obj"] != original["lib.obj"]
    changed = edit(odin, root, lib, lib.read_text().replace("= 1", "= 5"))
    assert changed["main.obj"] != body["main.obj"], "default argument change did not reach the caller"

    entry = cached_main_object(root, changed)
    good = entry.read_bytes()
    bad = good[:-1] + bytes([good[-1] ^ 1])
    entry.write_bytes(bad)
    fresh, _ = build(odin, root, "verify", corrupt=True)
    assert fresh == changed and entry.read_bytes() == bad, "verification must preserve the bad entry"
    compare(odin, root, generated=1)
    entry.write_bytes(good[:10])
    compare(odin, root, generated=1)
    entry.unlink()
    compare(odin, root, generated=1)
    compare(odin, root, "-debug")
    compare(odin, root, "-debug", generated=0)

    original = main.read_text()
    edit(odin, root, main, original.replace("lib.answer()", "lib.answer() + 1"), "-debug", generated=1)
    main.write_text(original)


def check_constant_inputs(odin, root):
    main, lib = source_files(root)
    caller = main.read_text()
    lib.write_text("""package lib
Box :: struct($T: typeid) {v: T}
apply :: proc(x: Box($T), $n: int) -> int {return int(x.v) + n}
N :: 42
""")
    expr = "lib.apply(lib.Box(int){v = 3}, lib.N) + int(type_info_of(lib.Box(int)).size)"
    edit(odin, root, main, caller.replace("lib.answer()", expr))
    for old, new in [("42", "43"), ("v: T", "v: T, b: int")]:
        edit(odin, root, lib, lib.read_text().replace(old, new))

    # A define can change both a nested layout and a polymorphic signature.
    lib.write_text("""package lib
Count :: #config(COUNT, 2)
Box :: struct($T: typeid) {items: [Count]T}
read :: proc(b: Box($T)) -> T {return b.items[Count-1]}
""")
    call = "lib.read(lib.Box(int){}) + size_of(lib.Box(int))"
    before = edit(odin, root, main, caller.replace("lib.answer()", call), "-define:COUNT=2")
    after = compare(odin, root, "-define:COUNT=3")
    assert before["main.obj"] != after["main.obj"], "configured layout did not reach the caller"

    data = lib.parent / "input.txt"
    data.write_text("a")
    lib.write_text('package lib\nData :: #load("input.txt", string)\n')
    first = edit(odin, root, main, caller.replace("lib.answer()", "int(lib.Data[0])"))
    changed = edit(odin, root, data, "b")
    assert first["main.obj"] != changed["main.obj"], "embedded data change did not reach the caller"


def check_read_only_calls(odin, root):
    main, lib = source_files(root)
    # At -o:size the loop can snapshot the array header only for read-only calls.
    lib.write_text("""package lib
count: int
read :: #force_no_inline proc(x: int) -> int {return x + 1}
""")
    main.write_text("""package main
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
    second = edit(odin, root, lib, lib.read_text().replace("+ 1", "+ 2"), "-o:size", generated=1)
    lib.write_text(lib.read_text().replace("return x", "count += 1; return x"))
    third = compare(odin, root, "-o:size", retry=True)
    assert compare(odin, root, "-o:size", generated=0) == third
    assert first["main.obj"] == second["main.obj"] != third["main.obj"], "range snapshot missed callee writes"

    # The intermediate procedure stays unchanged. Its effect on the
    # caller depends on a third module that can change independently.
    leaf = root / "src/leaf"
    leaf.mkdir()
    target = leaf / "leaf.odin"
    target.write_text(lib.read_text().replace("package lib", "package leaf"))
    lib.write_text("""package lib
import "../leaf"
read :: #force_no_inline proc(x: int) -> int {return leaf.read(x)}
""")
    writing = compare(odin, root, "-o:size")
    reading = edit(odin, root, target, target.read_text().replace("count += 1; ", ""), "-o:size")
    assert writing["main.obj"] != reading["main.obj"], "missed transitive callee writes"


def check_package_operands(odin, root):
    main, lib = source_files(root)
    lib.write_text("package lib\nfirst := 1\nsecond := 2\n")
    edit(odin, root, main, lib_result("lib.first if result == 0 else lib.second"))
    compare(odin, root, generated=0)
    edit(odin, root, lib, lib.read_text().replace("second := 2", "second := 3"), generated=1)


def check_instances(odin, root):
    main, lib = source_files(root)
    lib.write_text("""package lib
Box :: struct($T: typeid) {v: T}
add :: #force_no_inline proc(b: Box($T), $n: int) -> int {return int(b.v) + n}
""")
    call = 'lib.add(lib.Box(i32){1}, 2)'
    first = edit(odin, root, main, lib_result(call))

    # Padding a specialization must not move unrelated procedures between objects.
    original = lib.read_text()
    padding = "/*" + " " * (256*1024) + "*/"
    padded = edit(odin, root, lib, original.replace("return", padding + "return"), generated=1)
    assert padded == first, "a comment changed the specialization partition"
    edit(odin, root, lib, original, generated=1)

    edit(odin, root, main, lib_result(call + " + 1"), generated=1)
    added = edit(odin, root, main, lib_result(call + " + lib.add(lib.Box(i64){3}, 4)"))
    assert changed_objects(added, first) - {"main.obj"}, "missing specialization"
    assert edit(odin, root, main, lib_result(call)) == first, "stale specialization after removing its last caller"

    # CodeView only needs a forward declaration of Box in the caller.
    main.write_text(lib_caller("item.v = i32(lib.add(item, 2))", "item: lib.Box(i32)"))
    compare(odin, root, "-debug")
    edit(odin, root, lib, lib.read_text().replace("+ n", "- n"), "-debug", generated=1)


def check_sanitizer_attributes(odin, sanitizer):
    with temporary_root() as root:
        main, lib = source_files(root)
        lib.parent.mkdir(parents=True)
        main.write_text(lib_caller("result = lib.read_int(&x)", "x: int = 43\nresult: int"))
        flags = [f"-sanitize:{sanitizer}"]
        if sanitizer != "address":
            flags.append("-target:linux_amd64")
        attr = f"@(no_sanitize_{sanitizer})"
        # Keep the procedure at the same position when toggling the attribute.
        blank = "//" + "-" * (len(attr) - 2)
        for param, result in (("int", "int"), ("$T", "T")):
            source = f"""package lib
{attr}
read_int :: #force_no_inline proc(p: ^{param}) -> {result} {{return p^}}
"""
            for debug in DEBUG_MODES:
                original = edit(odin, root, lib, source, *flags, *debug)
                enabled = edit(odin, root, lib, source.replace(attr, blank), *flags, *debug)
                assert enabled["lib.obj"] != original["lib.obj"], (sanitizer, param, debug)
                assert edit(odin, root, lib, source, *flags, *debug) == original


def check_partition_boundaries(odin, root):
    main, lib = source_files(root)
    lib.write_text("""package lib
add :: #force_no_inline proc(x: int, $n: int) -> int {
    return (x + n) * 3 + (x - n) * 2
}
""")
    calls = "".join(f"    result = lib.add(result, {i})\n" for i in range(192))
    body = 'package main\nimport "lib"\nresult: int\nmain :: proc() {\n' + calls

    # Growing main raises the target part size without editing any specialization.
    # Each removed part can only merge into one surviving part.
    first = edit(odin, root, main, body + "}\n")
    fewer = edit(odin, root, main, body + "    result += 1\n" * 2048 + "}\n")
    old = {name for name in first if name.startswith("lib-")}
    new = {name for name in fewer if name.startswith("lib-")}
    assert new and new < old, "expected fewer library parts"
    assert len(changed_objects(first, fewer) & new) <= len(old - new), "unrelated library parts changed"
    assert edit(odin, root, main, body + "}\n") == first, "splitting did not restore the original objects"


def check_loads(odin, root):
    main, lib = source_files(root)
    data = root / "src/payload.bin"
    payload = bytes(range(256)) * 4096
    data.write_bytes(payload)
    lib.write_text("""package lib
Text :: #load("../payload.bin", string)
text :: proc() -> string {return Text}
""")
    main.write_text("""package main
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
    name, = [name for name in first if "$load$" in name]
    assert sum(obj.count(payload) for obj in first.values()) == 1, "expected one shared payload"
    assert payload in first[name], "payload was not split"
    compare(odin, root, generated=0)
    text = main.read_text().replace("b[7] == 7", "b[7] != 0")
    second = edit(odin, root, main, text, generated=1)
    assert second[name] == first[name] and second["main.obj"] != first["main.obj"]
    changed = payload[:7] + b"\x09" + payload[8:]
    data.write_bytes(changed)
    third = compare(odin, root)
    assert changed in third[name] and payload not in third[name], "stale data after same-size payload edit"
    # A load evaluated only at compile time must not put its bytes in the executable.
    main.write_text('package main\nN :: len(#load("payload.bin", string))\nresult: int\nmain :: proc() {result = N}\n')
    assert not any("$load$" in key for key in compare(odin, root)), "unused payload emitted"

    main.write_text('package main\nvalue: []byte\nmain :: proc() {value = #load("payload.bin")}\n')
    data.write_bytes(payload[:-1])
    assert not any("$load$" in key for key in compare(odin, root)), "small load should be inline"


def check_removed_consumers(odin):
    # Removing an import can leave every surviving declaration unchanged.
    for debug in DEBUG_MODES:
        for load in (False, True):
            with temporary_root() as root:
                main, lib = source_files(root)
                lib.parent.mkdir(parents=True)
                main.write_text(lib_result("lib.read()"))
                if load:
                    (lib.parent / "payload.bin").write_bytes(b"a" * (1 << 20))
                    data = 'Data :: #load("payload.bin", string)'
                    value = "len(Data)"
                    body = "s := lib.Data\nreturn int(s[lib.read()-1])"
                else:
                    data = "@(export)\nstate: int = 17"
                    value = "state"
                    body = "return lib.state"
                lib.write_text(f'package lib\n{data}\nread :: proc "contextless" () -> int {{return {value}}}\n')
                imports = main.parent / "imports.odin"
                for name in ("first", "second"):
                    user = main.parent / name / "user.odin"
                    user.parent.mkdir()
                    user.write_text(f'package {name}\nimport "../lib"\n@(export)\npeek_{name} :: proc "c" () -> int {{\n{body}\n}}\n')

                one = 'package main\n@(require) import "first"\n'
                edit(odin, root, imports, one + '@(require) import "second"\n', *debug)
                before = edit(odin, root, imports, one, *debug, generated=0)
                imports.write_text("package main\n")
                # Verification can repair the cache. Capture both warm outputs first.
                after, _ = build(odin, root, "cache", *debug)
                assert compare(odin, root, *debug, generated=0) == after
                if load:
                    assert any("$load$" in name for name in before)
                    assert not any("$load$" in name for name in after)
                else:
                    assert before["lib.obj"] != after["lib.obj"]


def check_link(odin, root):
    main, lib = source_files(root)
    link_cache = root / "link-cache"
    exe = root / "test.exe"
    seed = root / "src/seed/seed.odin"
    seed.parent.mkdir()
    seed.write_text('package seed\nfirst :: proc "contextless" () -> int {return 1}\nn := 1\n')
    lib.write_text("""package lib
import "../seed"
initial :: proc "contextless" () -> int {return 41}
state := initial() + seed.n - 1
read :: proc "contextless" ($T: typeid) -> T {return T(state)}
""")
    main.write_text(lib_caller("""
    assert(result == 42)
""", "result := lib.read(int) + 1"))

    def link(mode="incremental"):
        args = [odin, "build", main.parent, f"-out:{exe}", "-show-timings", f"-{mode}:{link_cache}"]
        log = compiler_output(args)
        subprocess.run([exe], check=True)
        return log

    link()
    exe.unlink()
    assert re.search(r"LLVM modules: [1-9]\d* skipped, 0 generated", link()), "warm link ran LLVM"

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
    manifest = project_cache(link_cache) / "manifest.odinc"
    manifest.write_bytes(manifest.read_bytes()[:-1])
    assert "Object cache: 0 reused," in link(), "accepted a truncated manifest"


def check_volatile(odin, root):
    main, lib = source_files(root)
    lib.write_text("""package lib
Stamp :: ODIN_COMPILE_TIMESTAMP
Next :: Stamp + 1
state: i64 = Next
stable :: #force_no_inline proc() -> i64 {return 1}
read :: #force_no_inline proc($T: typeid) -> T {return T(Next) + T(stable())}
""")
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
        assert not any("$volatile" in name for name in full), "volatile split without object caching"
        first, _ = build(odin, root, "cache", *flags)
        second, log = build(odin, root, "cache", *flags)
        changed = changed_objects(first, second)
        assert changed == {"builtin$volatile.obj"} and ", 1 generated," in log, (changed, log)
        assert re.search(r"LLVM modules: \d+ skipped, 1 generated", log), log
        assert {"main.obj", "lib.obj"} <= second.keys(), "stable code moved into the volatile module"
        verified, report = build(odin, root, "verify", *flags)
        assert f"{len(second)-1} verified," in report, report
        for name in second.keys() - changed:
            assert verified[name] == second[name], name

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
        args = [odin, "build", main.parent, f"-out:{exe}", "-show-timings", f"-incremental:{root / 'clock-cache'}"]
        log = compiler_output(args)
        stamps.append(int(subprocess.check_output([exe], text=True)))
    assert stamps[0] != stamps[1] and ", 1 generated," in log, (stamps, log)

    # A file-scope condition may leave only a debug constant in this object.
    main.write_text("""package main
when ODIN_COMPILE_TIMESTAMP > 0 { main :: proc() {} }
""")
    regular, _ = build(odin, root, "full", "-debug")
    cached, _ = build(odin, root, "cache", "-debug")
    symbol = b"ODIN_COMPILE_TIMESTAMP"
    if symbol in regular["builtin.obj"]:
        assert symbol in cached.get("builtin$volatile.obj", b""), "lost the timestamp debug constant"


def main(odin):
    with temporary_root() as root:
        check_basic_edits(odin, root)
        check_constant_inputs(odin, root)
        check_read_only_calls(odin, root)

        inlining.check_inlining(odin, root)
        inlining.check_forced_imports(odin, root)
        inlining.check_selective_imports(odin, root)
        inlining.check_loop_import_limits(odin, root)
        inlining.check_runtime_checks(odin, root)
        inlining.check_literal_dependencies(odin, root)

        check_instances(odin, root)
        for sanitizer in ("address", "thread", "memory"):
            check_sanitizer_attributes(odin, sanitizer)
        check_partition_boundaries(odin, root)
        symbols.check_lexical_scopes(odin, root)
        symbols.check_local_symbols(odin, root)
        symbols.check_shared_statics(odin, root)

        debug.check_codeview_checksums(odin, root)
        debug.check_source_locations(odin, root)
        debug.check_debug_types(odin, root)
        debug.check_debug_type_replay(odin, root)
        debug.check_debug_typeid(odin, root)
        platforms.check_elf_debugger(odin)
        platforms.check_glibc_versions(odin)
        platforms.check_darwin(odin)

        cache.check_manifest(odin, root)
        check_package_operands(odin, root)
        check_loads(odin, root)
        check_removed_consumers(odin)
        check_link(odin, root)
        check_volatile(odin, root)

        symbols.check_private_procedures(odin, root)
        symbols.check_runtime_locations(odin, root)
        symbols.check_default_arguments(odin, root)
        cache.check_profile_independence(odin, root)
        cache.check_procedure_profile(odin, root)
        overlays.check_shadow_overlays(odin, root)
        platforms.check_helper_names(odin)
        symbols.check_literal_names(odin)

    if sys.platform == "win32":
        for check in (overlays.check_overlay_reuse, overlays.check_overlay_links):
            for flags in DEBUG_MODES:
                with temporary_root() as root:
                    check(odin, root, flags)


if __name__ == "__main__":
    main(sys.argv[1])
