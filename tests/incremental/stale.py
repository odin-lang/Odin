"""Run from the repository root with python tests/incremental/stale.py <odin> [flags].

Each case edits one input that lowering uses, then checks that the program built from the
object cache prints the same number as a clean build of the edited source would.
"""

import concurrent.futures
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

from object_build import compiler_output, temporary_root


def build(odin, root, flags, env):
    exe = root / ("program.exe" if os.name == "nt" else "program")
    args = [odin, "build", root / "src", f"-out:{exe}", "-show-timings", f"-incremental:{root}/cache", *flags]
    return exe, compiler_output(args, env=env)


def run(odin, root, flags, env):
    exe, msg = build(odin, root, flags, env)
    p = subprocess.run([exe], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    reuse = re.search(r"Object cache: \d+ reused, \d+ generated", msg)
    return p.stdout.strip() if p.returncode == 0 else f"exit code {p.returncode:#x}", reuse and reuse[0]


def write(root, files):
    for name, text in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)


def check_edit(odin, flags, files, edited, before, after, root=None):
    with temporary_root() as tmp:
        env = None
        if root is not None:
            # The edit is inside base:runtime, which needs a copy of its own.
            shutil.copytree(root / "base", tmp / "root" / "base")
            (tmp / "root" / "bin").mkdir()
            for path in (root / "bin").glob("*"): # The linker lives here on Windows
                if path.is_file():
                    shutil.copy2(path, tmp / "root" / "bin")
            for name in ("core", "vendor", "shared"):
                (tmp / "root" / name).mkdir()
            env = dict(os.environ, ODIN_ROOT=str(tmp / "root"))

        write(tmp, files)
        original, _ = run(odin, tmp, flags, env)
        if original != str(before):
            raise AssertionError(f"the program printed {original} before the edit, expected {before}")
        write(tmp, edited)
        try:
            cached, reuse = run(odin, tmp, flags, env)
        except AssertionError as e:
            errors = "\n".join(line for line in str(e).splitlines() if "rror" in line)
            raise AssertionError(f"the edited program did not build from the cache\n{errors or e}")
        if cached != str(after):
            raise AssertionError(f"stale: printed {cached}, expected {after} ({reuse})")
        return reuse


MAIN = """package main
import "base:runtime"
import "lib"
import "mid"
import "user"
main :: proc() {
	%s
	runtime.print_int(user.get(%s))
}
"""


def layout(lib, change, mid, body, setup, before, after, params="h: ^mid.Holder", args="&h"):
    """Only lib changes. user reaches its types through mid, so nothing in user names them."""
    files = {
        "src/lib/lib.odin":   "package lib\n" + lib + "\n",
        "src/mid/mid.odin":   'package mid\nimport "../lib"\nimport "base:intrinsics"\n_ :: intrinsics\n' + mid + "\n",
        "src/user/user.odin": 'package user\nimport "../mid"\nimport "base:intrinsics"\n_ :: intrinsics\n'
                              f"get :: proc({params}) -> (n: int) {{\n\t{body}\n}}\n",
        "src/main.odin":      MAIN % (setup, args),
    }
    old, new = change
    if old not in lib:
        raise AssertionError(f"{old} is not in the library")
    return files, {"src/lib/lib.odin": files["src/lib/lib.odin"].replace(old, new, 1)}, before, after


FOO   = "Foo :: struct {b: int, a: int}"
GROW  = ("b: int", "b: [4]int")
ITEMS = "Holder :: struct {p, q: ^lib.Foo, items: [^]lib.Foo}"
FOOS  = "f: [3]lib.Foo\n\th := mid.Holder{&f[0], &f[2], &f[0]}"

ARRAY  = "Array :: distinct [4]int"
WIDEN  = ("[4]", "[6]")
ARRAYS = "Holder :: struct {p: ^lib.Array}"
FILLED = "a: lib.Array\n\tfor &x in a {x = 1}\n\th := mid.Holder{&a}"

# An edit to Pad moves the fields after it in a struct whose own text is unchanged.
PAD = "Pad :: struct {x: int}\n"
MOVE = ("x: int", "x: [4]int")

LAYOUTS = {
    # The size of a pointer's element
    "slice of a multi-pointer": layout(FOO, GROW, ITEMS,
        "q := h.items[1:]\n\treturn int(uintptr(q) - uintptr(h.items))", FOOS, 16, 40),
    "ptr_offset": layout(FOO, GROW, ITEMS,
        "return int(uintptr(intrinsics.ptr_offset(h.p, 1)) - uintptr(h.p))", FOOS, 16, 40),
    # This one already passes, since the instance's signature names the type.
    "ptr_offset in a polymorphic procedure": layout(FOO, GROW,
        ITEMS + "\nnext :: proc(p: ^$T) -> ^T {return intrinsics.ptr_offset(p, 1)}",
        "return int(uintptr(mid.next(h.p)) - uintptr(h.p))", FOOS, 16, 40),
    "ptr_sub": layout(FOO, GROW, ITEMS, "return intrinsics.ptr_sub(h.q, h.p)", FOOS, 2, 2),

    # Offsets followed by `using` and by implicit subtype conversions
    "subtype argument": layout("Base :: struct {x: int}\nFoo :: struct {b: int, using base: Base}", GROW,
        "Holder :: struct {d: ^lib.Foo}\ntake :: proc(b: ^lib.Base) -> int {return b.x}",
        "return mid.take(h.d)", "d: lib.Foo\n\td.base.x = 7\n\th := mid.Holder{&d}", 7, 7),
    "subtype argument through two pointers": layout(
        PAD + "Base :: struct {y: int}\nMiddle :: struct {pad: Pad, using base: Base}", MOVE,
        "Derived :: struct {using m: ^lib.Middle}\nHolder :: struct {d: ^Derived}\n"
        "take :: proc(b: ^lib.Base) -> int {return b.y}",
        "return mid.take(h.d)",
        "m: lib.Middle\n\tm.base.y = 7\n\td := mid.Derived{&m}\n\th := mid.Holder{&d}", 7, 7),
    "using pointer to a moved field": layout(PAD + "Foo :: struct {pad: Pad, a: int}", MOVE,
        "Holder :: struct {using inner: ^lib.Foo}",
        "return h.a", "f: lib.Foo\n\tf.a = 7\n\th := mid.Holder{&f}", 7, 7),
    "two using pointers": layout(PAD + "Foo :: struct {a: int}\nMiddle :: struct {pad: Pad, using f: ^Foo}", MOVE,
        "Holder :: struct {using m: ^lib.Middle}",
        "return h.a", "f := lib.Foo{7}\n\tm: lib.Middle\n\tm.f = &f\n\th := mid.Holder{&m}", 7, 7),

    # Operations which look through a pointer without an explicit dereference
    "union type assertion": layout("A :: struct {v: int}\nB :: struct {v: int}\nU :: union {A, B}", ("{A, B}", "{B, A}"),
        "Holder :: struct {u: ^lib.U}\nA :: lib.A",
        "_, ok := h.u.(mid.A)\n\treturn int(ok)", "u: lib.U = lib.A{1}\n\th := mid.Holder{&u}", 1, 1),
    "field offset through a union of pointers": layout(FOO, GROW,
        "Foo :: lib.Foo\nHolder :: struct {u: union {^Foo, ^int}}",
        "#partial switch v in h.u {case ^mid.Foo: return int(uintptr(&v.a) - uintptr(v))}\n\treturn 0",
        "f: lib.Foo\n\th := mid.Holder{&f}", 8, 32),
    "range over an array pointer": layout(ARRAY, WIDEN, ARRAYS,
        "for x in h.p {n += x}\n\treturn", FILLED, 4, 6),
    "slice of an array pointer": layout(ARRAY, WIDEN, ARRAYS,
        "return len(h.p[:])", FILLED, 4, 6),
    "bounds check of an array pointer": layout(ARRAY, WIDEN, ARRAYS,
        "return h.p[i]", FILLED, 1, 1, "h: ^mid.Holder, i: int", "&h, len(a)-1"),
    "column of a matrix pointer": layout("M :: distinct matrix[2, 2]int", ("[2, 2]", "[3, 2]"),
        "Holder :: struct {m: ^lib.M}",
        "return h.m[0, 1]", "m: lib.M\n\tm[0, 1] = 7\n\th := mid.Holder{&m}", 7, 7),
    "range over an enumerated array pointer": layout("E :: enum {A, B, C}", ("C}", "C, D}"),
        "Holder :: struct {p: ^[lib.E]int}",
        "for x in h.p {n += x}\n\treturn", "a: [lib.E]int\n\tfor &x in a {x = 1}\n\th := mid.Holder{&a}", 3, 4),
    "range over a map pointer": layout("K :: struct {a, b: u32}", ("a, b: u32", "b, z, a: u32"),
        "Holder :: struct {m: ^map[lib.K]int}",
        "for _, v in h.m {n += v}\n\treturn",
        "m: map[lib.K]int\n\tm[lib.K{a = 1}] = 5\n\tm[lib.K{a = 2}] = 6\n\th := mid.Holder{&m}", 11, 11),

    # Unnamed types. Other makes the compiler hash and size them before user is lowered, so nothing
    # but the type itself leads user back to the named type inside it.
    "ptr_sub of an array pointer": layout(FOO, GROW, "Holder :: struct {p, q: ^[2]lib.Foo}",
        "return intrinsics.ptr_sub(h.q, h.p)", "f: [3][2]lib.Foo\n\th := mid.Holder{&f[0], &f[2]}", 2, 2),
    "ptr_offset of an enumerated array pointer": layout("E :: enum {A, B, C}", ("C}", "C, D}"),
        "List :: [lib.E]int\nOther :: struct {l: List, p: ^^List}\nHolder :: struct {p: ^List}",
        "return int(uintptr(intrinsics.ptr_offset(h.p, 1)) - uintptr(h.p))",
        "l: [lib.E]int\n\th := mid.Holder{&l}", 24, 32),
    "ptr_offset of a bit_set pointer": layout("E :: enum {A, B, C}", ("C}", "C, D = 20}"),
        "Set :: bit_set[lib.E]\nOther :: struct {s: Set, p: ^^Set}\nHolder :: struct {p: ^Set}",
        "return int(uintptr(intrinsics.ptr_offset(h.p, 1)) - uintptr(h.p))",
        "s: bit_set[lib.E]\n\th := mid.Holder{&s}", 1, 4),
}


def tags(tag, change, body, main, before, after):
    """Only a file tag changes. The declarations keep their text and their line numbers."""
    old, new = change
    user = tag + "\npackage user\n" + body + "\n"
    return {"src/user/user.odin": user, "src/main.odin": main}, {"src/user/user.odin": user.replace(old, new, 1)}, before, after


HOOKS = """package main
import "base:runtime"
import "user"
hits: int
@(instrumentation_enter)
enter :: proc "contextless" (proc_address, call_site_return_address: rawptr, loc: runtime.Source_Code_Location) {
	// Comparing the strings would call an instrumented procedure.
	if raw_data(loc.procedure)[0] == 'w' {hits += 1}
}
@(instrumentation_exit)
leave :: proc "contextless" (proc_address, call_site_return_address: rawptr, loc: runtime.Source_Code_Location) {}
main :: proc() {
	user.work()
	runtime.print_int(hits)
}
"""
NO_HOOKS = re.sub(r"@\(instrumentation_enter\).*?(?=main ::)", "", HOOKS, flags=re.S)
WORK = "package user\nwork :: proc() {n += 1}\nn: int\n"

# Enough entries to split RTTI across modules. Changing one array bound moves another
# array's slot without moving the pointer record that references it.
RTTI = """package main
import "base:runtime"
main :: proc() {
	a := [?]typeid{
		%s
		typeid_of([4018]int),
	}
	for id, i in a[:len(a)-1] {
		p := type_info_of(id).variant.(^runtime.Type_Info_Pointer)
		if p.elem.size != (1000+i)*size_of(int) {
			runtime.print_int(1000+i)
			return
		}
	}
	runtime.print_int(0)
}
""" % "\n\t\t".join(f"typeid_of(^[{i}]int)," for i in range(1000, 2700))

STARTUP = """package main
import "base:runtime"
n: int
@(init)
mark :: proc "contextless" () {n = 42}
main :: proc() {runtime.print_int(n)}
"""

FIELD_FLAGS = """package main
import "base:runtime"
Base :: struct {x: int}
Thing :: struct {using b: Base}
main :: proc() {
	named := type_info_of(Thing).variant.(^runtime.Type_Info_Named)
	record := named.base.variant.(^runtime.Type_Info_Struct)
	runtime.print_int(int(transmute(u8)record.field_flags[0]))
}
"""

OTHERS = {
    "init changed to fini": ({"src/main.odin": STARTUP}, {"src/main.odin": STARTUP.replace("@(init)", "@(fini)")}, 42, 0),
    "RTTI subtype flag on a using field": ({"src/main.odin": FIELD_FLAGS},
                                           {"src/main.odin": FIELD_FLAGS.replace("using b", "using #subtype b")}, 1, 3),
    "cross-module RTTI reference": ({"src/main.odin": RTTI}, {"src/main.odin": RTTI.replace("[4018]", "[4019]")}, 0, 0),
    "feature flag of a file": tags("#+feature integer-division-by-zero:zero", (":zero", ":self"),
        '@(optimization_mode="none")\ndiv :: proc "contextless" (a, b: int) -> int {return a / b}',
        'package main\nimport "base:runtime"\nimport "user"\nmain :: proc() {\n\tz := 0\n\truntime.print_int(user.div(7, z))\n}\n',
        0, 7),
    "no-instrumentation tag of a file": tags("// Same number of lines", ("// Same number of lines", "#+no-instrumentation"),
        WORK.split("\n", 1)[1], HOOKS, 1, 0),

    # Every instrumented procedure calls the hooks, and none of them name one.
    "instrumentation added": ({"src/user/user.odin": WORK, "src/main.odin": NO_HOOKS}, {"src/main.odin": HOOKS}, 0, 1),
    "instrumentation removed": ({"src/user/user.odin": WORK, "src/main.odin": HOOKS}, {"src/main.odin": NO_HOOKS}, 1, 0),
    "instrumentation renamed": ({"src/user/user.odin": WORK, "src/main.odin": HOOKS},
                                {"src/main.odin": HOOKS.replace("enter ::", "entered ::").replace("+= 1", "+= 2")}, 1, 2),
}


def check_runtime_call(odin, flags, root):
    """The backend calls the bounds check itself. Nothing in the caller's source refers to it."""
    path = "base/runtime/error_checks.odin"
    text = (root / path).read_text()
    edited, count = re.subn(r'(?m)^(bounds_check_error_contextless :: .*?proc )"contextless"', r'\1"c"', text)
    if count != 1:
        raise AssertionError("cannot find bounds_check_error_contextless")
    files = {
        "src/user/user.odin": 'package user\nat :: proc "contextless" (a: []int, i: int) -> int {return a[i]}\n',
        "src/main.odin": 'package main\nimport "base:runtime"\nimport "user"\nmain :: proc() {\n'
                         "\ta := [3]int{1, 2, 3}\n\truntime.print_int(user.at(a[:], 1))\n}\n",
    }
    return check_edit(odin, flags, files, {"root/" + path: edited}, 2, 2, root)


def check_overlay(odin, flags, root):
    """A procedure's patch can look inside a type which its unpatched module never did."""
    if os.name != "nt":
        return "skipped: overlays need Windows"
    files, grow, _, _ = layout(FOO, GROW, "Holder :: struct {p: ^lib.Foo}\nHUNDRED :: 100",
        "return kept()\n}\nkept :: proc() -> int {\n\treturn mid.HUNDRED",
        "f: [2]lib.Foo\n\th := mid.Holder{&f[0]}", 100, 140, "p: rawptr", "&h")
    user = "src/user/user.odin"
    patch = {user: files[user].replace("return kept()",
        "h := (^mid.Holder)(p); return int(uintptr(intrinsics.ptr_offset(h.p, 1)) - uintptr(h.p)) + kept()")}

    flags = ("-o:none", *(f for f in flags if f == "-debug"))
    with temporary_root() as tmp:
        for edit, expected in [(files, 100), (patch, 116), (grow, 140)]:
            write(tmp, edit)
            printed, reuse = run(odin, tmp, flags, None)
            if printed != str(expected):
                raise AssertionError(f"stale: printed {printed}, expected {expected} ({reuse})")
    return reuse


def check_compiler_identity(odin, flags, root):
    """A rebuilt compiler can emit different code without a new version, commit or path."""
    if sys.platform == "darwin":
        return "skipped: an edited executable needs a new signature"
    with temporary_root() as tmp:
        compiler = tmp / odin.name
        shutil.copy2(odin, compiler)
        env = dict(os.environ, ODIN_ROOT=str(root), PATH=str(odin.parent) + os.pathsep + os.environ["PATH"])
        write(tmp, {"src/main.odin": "package main\nmain :: proc() {}\n"})
        build(compiler, tmp, flags, env)
        _, msg = build(compiler, tmp, flags, env)
        if ", 0 generated" not in msg:
            raise AssertionError(f"the same compiler did not reuse its own objects\n{msg}")
        # Trailing bytes change the file and leave the program alone.
        with compiler.open("ab") as f:
            f.write(b"\0" * 16)
        _, msg = build(compiler, tmp, flags, env)
        if "Object cache: 0 reused" not in msg:
            raise AssertionError("reused objects from another compiler")
        return re.search(r"Object cache: \d+ reused, \d+ generated", msg)[0]


def main(odin, *flags):
    odin = Path(odin).resolve()
    root = Path(os.environ.get("ODIN_ROOT", odin.parent))
    flags = flags or ("-o:none",)

    failed = 0
    with concurrent.futures.ThreadPoolExecutor(4) as pool:
        work = {name: pool.submit(check_edit, odin, flags, *case) for name, case in (LAYOUTS | OTHERS).items()}
        work["calling convention of a runtime procedure"] = pool.submit(check_runtime_call, odin, flags, root)
        work["type used by a patched procedure"] = pool.submit(check_overlay, odin, flags, root)
        work["compiler identity"] = pool.submit(check_compiler_identity, odin, flags, root)
        for name, result in work.items():
            try:
                print(f"ok      {name}: {result.result()}")
            except AssertionError as e:
                failed += 1
                lines = str(e).splitlines()
                print(f"FAILED  {name}: " + "\n        ".join(lines[:4]))
    print(f"{len(work)-failed} of {len(work)} passed")
    if failed:
        sys.exit(1)


if __name__ == "__main__":
    main(*sys.argv[1:])
