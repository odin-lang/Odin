"""Compare incremental objects with independent separate-module builds."""

import re
import subprocess
import sys
import tempfile
from pathlib import Path


def build(odin, root, mode, *flags, corrupt=False):
    cache = root / "cache"
    with tempfile.TemporaryDirectory(dir=root) as out:
        flag = {
            "full": "-use-separate-modules",
            "cache": f"-internal-object-cache:{cache}",
            "verify": f"-internal-verify-object-cache:{cache}",
        }[mode]
        args = [odin, "build", root / "src", "-build-mode:obj", f"-out:{out}", flag, *flags]
        p = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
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


def compare(odin, root, *flags, generated=None):
    cached, msg = build(odin, root, "cache", "-thread-count:8", *flags)
    full, _ = build(odin, root, "full", "-thread-count:1", *flags)
    verified, report = build(odin, root, "verify", "-thread-count:4",
                             "-internal-shuffle-global-entities:1879", *flags)
    if full != cached or full != verified:
        names = full.keys() | cached.keys() | verified.keys()
        raise AssertionError([k for k in names if not full.get(k) == cached.get(k) == verified.get(k)])
    match = re.search(r"Object cache: (\d+) reused, (\d+) generated", msg)
    if not match or sum(map(int, match.groups())) != len(full):
        raise AssertionError(msg)
    if generated is not None and int(match[2]) != generated:
        raise AssertionError(msg)
    if f"0 reused, {len(full)} generated, {len(full)} verified," not in report:
        raise AssertionError(report)
    print(msg.strip())
    return full


def check_reset(odin, root):
    out = root / "out"
    out.mkdir()
    cache = out / ".odin-cache" / "objects"
    base = [odin, "build", root / "src", "-build-mode:obj", f"-out:{out}"]
    for flag in ("-internal-object-cache", "-internal-verify-object-cache"):
        subprocess.run([*base, flag], check=True)
    if not (cache / "object-main.odinc").is_file():
        raise AssertionError("missing default object cache")
    subprocess.run([odin, "clear-cache", f"-out:{out}"], check=True)
    if cache.exists() or not (out / "main.obj").is_file():
        raise AssertionError("clear-cache must leave build outputs intact")
    report = subprocess.check_output([*base, "-internal-object-cache"], stderr=subprocess.STDOUT, text=True)
    if "Object cache: 0 reused," not in report:
        raise AssertionError(report)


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
        check_reset(odin, root)
        original = compare(odin, root)
        compare(odin, root, "-keep-temp-files", generated=0)
        lib.write_text(lib.read_text().replace("+ 2", "+ 3"))
        edit = compare(odin, root, generated=1)
        if edit["main.obj"] != original["main.obj"] or edit["lib.obj"] == original["lib.obj"]:
            raise AssertionError("expected only the callee to change")
        lib.write_text(lib.read_text().replace("= 1", "= 5"))
        changed = compare(odin, root)
        if changed["main.obj"] == edit["main.obj"]:
            raise AssertionError("default argument change did not reach the caller")

        entry = root / "cache" / "object-main.odinc"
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

        lib.write_text("""package lib
Box :: struct($T: typeid) {v: T}
apply :: proc(x: Box($T), $n: int) -> int {return int(x.v) + n}
N :: 42
""")
        main_file = src / "main.odin"
        expr = "lib.apply(lib.Box(int){v = 3}, lib.N) + int(type_info_of(lib.Box(int)).size)"
        main_file.write_text(main_file.read_text().replace("lib.answer()", expr))
        compare(odin, root)
        lib.write_text(lib.read_text().replace("42", "43"))
        compare(odin, root)
        lib.write_text(lib.read_text().replace("v: T", "v: T, b: int"))
        compare(odin, root)

        data = lib.parent / "input.txt"
        data.write_text("a")
        lib.write_text('package lib\nData :: #load("input.txt", string)\n')
        main_file.write_text(main_file.read_text().replace(expr, "int(lib.Data[0])"))
        first = compare(odin, root)
        data.write_text("b")
        if first["main.obj"] == compare(odin, root)["main.obj"]:
            raise AssertionError("embedded data change did not reach the caller")


if __name__ == "__main__":
    main(sys.argv[1])
