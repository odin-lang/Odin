"""Debug locations, CodeView checksum patching and shared type emission."""

import hashlib

from object_build import build, cached_main_object, check_reuse, compare, edit, project_cache, source_files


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
        reverted = not a and not b
        assert original.exists() == reverted, "expected only the current checksum variant in the cache"
        assert (patched == before) == reverted, "only a revert should reproduce the original object"

        # The next build must reuse the new manifest without patching a second time.
        assert compare(odin, root, "-debug", generated=0) == patched, "patched objects differ from fresh emission"

    # Verification must also exercise the patch when starting from the old manifest.
    helper.write_text(function + "// verify")
    fresh, log = build(odin, root, "verify", "-debug")
    assert "CodeView checksums: 1 patched" in log and f"{len(fresh)} verified," in log, log

    # A checksum-only edit still needs LLVM if the previous object is missing.
    cached_main_object(root, fresh).unlink()
    edit(odin, root, helper, function + "// missing", "-debug", generated=1)

    # Moving a line changes debug locations. It must never be a patch candidate.
    edit(odin, root, main, "\n" + program, "-debug", generated=1)

    # Remapped paths must regenerate the object even for checksum-only changes.
    flags = ("-debug", f"-path-prefix-map:{src}=.")
    build(odin, root, "cache", *flags)
    edit(odin, root, helper, function + "// remapped", *flags, generated=1)
    helper.unlink()


def check_source_locations(odin, root):
    main, lib = source_files(root)
    other = lib.with_name("other.odin")

    # A public declaration's line can be observable in another module without -debug.
    main.write_text("""package main
import "lib"
main :: proc() {assert(#location(lib.work).line > 0)}
""")
    lib.write_text("package lib\nwork :: proc() {}\n")
    build(odin, root, "cache")
    edit(odin, root, lib, "package lib\n\nwork :: proc() {}\n")

    # The printed expression includes the literal's offset even when its line and column are unchanged.
    for default, arg in (("#caller_expression", ""), ("#caller_expression(f)", "f = ")):
        source = f"""package main
show :: proc(f: proc(), text := {default}) -> string {{return text}}
main :: proc() {{assert(len(show({arg}proc() {{}})) > 0)}}
"""
        main.write_text(source)
        build(odin, root, "cache")
        edit(odin, root, main, "/*shift*/" + source)

    main.write_text('package main\nimport "lib"\nmain :: proc() {lib.work()}\n')
    source = """package lib
finish :: proc() {}
@(deferred_none=finish)
work :: proc() {}
"""
    lib.write_text(source)
    build(odin, root, "cache", "-debug")
    edit(odin, root, lib, source.replace("work ::", "\nwork ::"), "-debug")

    # Keep both files present while the shared definition changes line, then file.
    main.write_text('package main\nimport "lib"\nmain :: proc() {x: lib.Item; assert(x.value == 0)}\n')
    record = "Item :: struct {value: int}\n"
    other.write_text("package lib\n")
    lib.write_text("package lib\n" + record)
    build(odin, root, "cache", "-debug")
    edit(odin, root, lib, "package lib\n\n" + record, "-debug")
    lib.write_text("package lib\n")
    edit(odin, root, other, "package lib\n\n" + record, "-debug")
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
    edit(odin, root, lib, source.replace("Box ::", "\nBox ::"), "-debug")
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
    edit(odin, root, lib, source, "-debug")
    edit(odin, root, lib, source.replace("f := proc() {\n", "f :=\nproc() {"), "-debug")


def check_debug_types(odin, root):
    main, lib = source_files(root)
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
    edit(odin, root, lib, source, "-debug", generated=1)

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
    for text, generated in [
        (source, None),
        (source.replace("{{1}}", "{{2}}"), 1),
        (source.replace("v: i32", "v: i64"), 2),
    ]:
        edit(odin, root, main, text, "-debug", generated=generated)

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
    assert any(removed.get(k) != v for k, v in shared.items() if "$debug_types" in k), "last type request lost"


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

    moved = edit(odin, root, lib, header + "\n" + node, "-debug", generated=len(parts))
    assert any(original[k] != moved[k] for k in parts)

    # The old request can no longer be resolved. Regenerate its consumer too.
    lib.write_text(header)
    edit(odin, root, other, header + node, "-debug", generated=len(parts) + 1)
    compare(odin, root, "-debug", generated=0)
    other.unlink()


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
    edited = edit(odin, root, main, main.read_text().replace("[77]", "[78]"), "-debug", generated=3)
    assert b"[77]int" in original[enum] and b"[77]int" not in edited[enum], "stale typeid enumerators"
    assert b"[78]int" in edited[enum], "missing typeid enumerator"
    assert all(edited.get(k) == data for k, data in original.items() if "$debug_types$" in k)

    # No consumer will queue a debug type request when every other module is cached.
    entry, = project_cache(root / "cache").glob("object-*$debug_typeid-*.obj")
    entry.unlink()
    assert compare(odin, root, "-debug", generated=1) == edited, "could not reconstruct the typeid enum"
    compare(odin, root, "-debug", generated=0)
