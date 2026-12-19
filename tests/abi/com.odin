// The "com" calling convention against the platform C++ compiler: `run.bat` and `run.sh` build `com.cpp` first.
// Odin calls the methods of an interface C++ implements, C++ calls the methods of one Odin implements,
// and Odin calls its own. `com.cpp` has the same interface and the same formulas.
package abi_com

import "core:testing"

foreign import lib "build/com_cpp.o"

S1  :: struct { a: u8 }
S4  :: struct { a: i32 }
S8  :: struct { a, b: i32 }
F2  :: struct { x, y: f32 }
D1  :: struct { x: f64 }
F3  :: struct { x, y, z: f32 }
S16 :: struct { a, b: i64 }
S20 :: struct { a, b, c, d, e: i32 }
S40 :: struct { a, b, c, d, e: f64 }
U8  :: struct #raw_union { i: i64, d: f64 }
V4  :: #simd[4]f32

// Windows only: types C has no name for, which MSVC returns as the struct each stands for
E0  :: struct {}
A3  :: [3]i32
C8  :: complex64
M4  :: matrix[2, 2]f32

IComTest :: struct {
	vtable: ^IComTest_VTable,
}

IComTest_VTable :: struct {
	get_s1:  proc "com" (this: ^IComTest, seed: i32) -> S1,
	get_s4:  proc "com" (this: ^IComTest, seed: i32) -> S4,
	get_s8:  proc "com" (this: ^IComTest, seed: i32) -> S8,
	get_f2:  proc "com" (this: ^IComTest, seed: i32) -> F2,
	get_d1:  proc "com" (this: ^IComTest, seed: i32) -> D1,
	get_f3:  proc "com" (this: ^IComTest, seed: i32) -> F3,
	get_s16: proc "com" (this: ^IComTest, seed: i32) -> S16,
	get_s20: proc "com" (this: ^IComTest, seed: i32) -> S20,
	get_s40: proc "com" (this: ^IComTest, seed: i32) -> S40,
	get_u8:  proc "com" (this: ^IComTest, seed: i32) -> U8,
	get_v4:  proc "com" (this: ^IComTest, seed: f32) -> V4,
	get_i32: proc "com" (this: ^IComTest, seed: i32) -> i32,
	get_i64: proc "com" (this: ^IComTest, seed: i32) -> i64,
	get_f32: proc "com" (this: ^IComTest, seed: f32) -> f32,
	get_f64: proc "com" (this: ^IComTest, seed: f64) -> f64,
	get_ptr: proc "com" (this: ^IComTest, p: rawptr) -> rawptr,
	mixed:   proc "com" (this: ^IComTest, a: i32, b: f32, c: f64, d: S16, e: i64, f: f32) -> S20,
	sum:     proc "com" (this: ^IComTest, a: S8, b: F3, c: S40) -> i32,
	set:     proc "com" (this: ^IComTest, value: i32),
	get:     proc "com" (this: ^IComTest) -> i32,
	// Windows only
	get_e0:  proc "com" (this: ^IComTest, seed: i32) -> E0,
	get_a3:  proc "com" (this: ^IComTest, seed: i32) -> A3,
	get_c8:  proc "com" (this: ^IComTest, seed: i32) -> C8,
	get_m4:  proc "com" (this: ^IComTest, seed: i32) -> M4,
}

@(default_calling_convention="c")
foreign lib {
	com_cpp_object   :: proc() -> ^IComTest ---
	com_check_object :: proc(obj: ^IComTest) -> i32 ---
}

Odin_Com_Test :: struct {
	using com: IComTest,
	value:     i32,
}

odin_vtable := IComTest_VTable{
	get_s1  = proc "com" (this: ^IComTest, seed: i32) -> S1  { return {u8(seed+1)} },
	get_s4  = proc "com" (this: ^IComTest, seed: i32) -> S4  { return {seed+2} },
	get_s8  = proc "com" (this: ^IComTest, seed: i32) -> S8  { return {seed+3, seed*2} },
	get_f2  = proc "com" (this: ^IComTest, seed: i32) -> F2  { return {f32(seed)+0.5, f32(seed)*2} },
	get_d1  = proc "com" (this: ^IComTest, seed: i32) -> D1  { return {f64(seed)+0.25} },
	get_f3  = proc "com" (this: ^IComTest, seed: i32) -> F3  { return {f32(seed), f32(seed)+1, f32(seed)+2} },
	get_s16 = proc "com" (this: ^IComTest, seed: i32) -> S16 { return {i64(seed)+4, i64(seed)<<33} },
	get_s20 = proc "com" (this: ^IComTest, seed: i32) -> S20 { return {seed, seed+1, seed+2, seed+3, seed+4} },
	get_s40 = proc "com" (this: ^IComTest, seed: i32) -> S40 {
		s := f64(seed)
		return {s, s+0.5, s+1.5, s+2.5, s+3.5}
	},
	get_u8  = proc "com" (this: ^IComTest, seed: i32) -> U8  { return {i = i64(seed)*1000003} },
	get_v4  = proc "com" (this: ^IComTest, seed: f32) -> V4  { return {seed, seed+1, seed+2, seed+3} },
	get_i32 = proc "com" (this: ^IComTest, seed: i32) -> i32 { return seed*7 },
	get_i64 = proc "com" (this: ^IComTest, seed: i32) -> i64 { return i64(seed)<<40 },
	get_f32 = proc "com" (this: ^IComTest, seed: f32) -> f32 { return seed*0.5 },
	get_f64 = proc "com" (this: ^IComTest, seed: f64) -> f64 { return seed*0.25 },
	get_ptr = proc "com" (this: ^IComTest, p: rawptr) -> rawptr { return rawptr(uintptr(p)+8) },
	mixed   = proc "com" (this: ^IComTest, a: i32, b: f32, c: f64, d: S16, e: i64, f: f32) -> S20 {
		return {a, i32(b), i32(c), i32(d.a+d.b), i32(e)+i32(f)}
	},
	sum     = proc "com" (this: ^IComTest, a: S8, b: F3, c: S40) -> i32 {
		return a.a + a.b + i32(b.x+b.y+b.z) + i32(c.a+c.b+c.c+c.d+c.e)
	},
	set     = proc "com" (this: ^IComTest, value: i32) { (^Odin_Com_Test)(this).value = value },
	get     = proc "com" (this: ^IComTest) -> i32 { return (^Odin_Com_Test)(this).value },
	get_e0  = proc "com" (this: ^IComTest, seed: i32) -> E0 {
		(^Odin_Com_Test)(this).value = seed
		return {}
	},
	get_a3  = proc "com" (this: ^IComTest, seed: i32) -> A3 { return {seed, seed+1, seed+2} },
	get_c8  = proc "com" (this: ^IComTest, seed: i32) -> C8 { return complex(f32(seed), -f32(seed)) },
	get_m4  = proc "com" (this: ^IComTest, seed: i32) -> M4 {
		s := f32(seed)
		return transmute(M4)[4]f32{s, s+1, s+2, s+3}
	},
}

// Calls every method of `obj`, as `com_check_object` does
check_object :: proc(t: ^testing.T, obj: ^IComTest) {
	vt := obj.vtable
	testing.expect_value(t, vt.get_s1(obj, 10),  S1{11})
	testing.expect_value(t, vt.get_s4(obj, 10),  S4{12})
	testing.expect_value(t, vt.get_s8(obj, 10),  S8{13, 20})
	testing.expect_value(t, vt.get_f2(obj, 10),  F2{10.5, 20})
	testing.expect_value(t, vt.get_d1(obj, 10),  D1{10.25})
	testing.expect_value(t, vt.get_f3(obj, 10),  F3{10, 11, 12})
	testing.expect_value(t, vt.get_s16(obj, 10), S16{14, 10<<33})
	testing.expect_value(t, vt.get_s20(obj, 10), S20{10, 11, 12, 13, 14})
	testing.expect_value(t, vt.get_s40(obj, 10), S40{10, 10.5, 11.5, 12.5, 13.5})
	testing.expect_value(t, vt.get_u8(obj, 10).i, 10000030)
	testing.expect_value(t, transmute([4]f32)vt.get_v4(obj, 10), [4]f32{10, 11, 12, 13})
	testing.expect_value(t, vt.get_i32(obj, 10), 70)
	testing.expect_value(t, vt.get_i64(obj, 10), 10<<40)
	testing.expect_value(t, vt.get_f32(obj, 10), 5)
	testing.expect_value(t, vt.get_f64(obj, 10), 2.5)
	buf: [16]u8
	testing.expect_value(t, vt.get_ptr(obj, &buf[0]), rawptr(&buf[8]))
	testing.expect_value(t, vt.mixed(obj, 1, 2, 3, S16{4, 5}, 6, 7), S20{1, 2, 3, 9, 13})
	testing.expect_value(t, vt.sum(obj, S8{1, 2}, F3{3, 4, 5}, S40{6, 7, 8, 9, 10}), 55)
	vt.set(obj, 42)
	testing.expect_value(t, vt.get(obj), 42)

	when ODIN_OS == .Windows {
		_ = vt.get_e0(obj, 99)
		testing.expect_value(t, vt.get(obj), 99)
		testing.expect_value(t, vt.get_a3(obj, 10), A3{10, 11, 12})
		testing.expect_value(t, vt.get_c8(obj, 10), complex(f32(10), -10))
		testing.expect_value(t, transmute([4]f32)vt.get_m4(obj, 10), [4]f32{10, 11, 12, 13})

		// The callee returns the hidden pointer, and MSVC callers read the result through it.
		// A method seen as the C function it is: `S4 *get_s4(IComTest *this, S4 *result, int seed)`.
		Get_S4 :: proc "system" (this: ^IComTest, result: ^S4, seed: i32) -> ^S4
		get_s4 := (^Get_S4)(uintptr(vt) + offset_of(IComTest_VTable, get_s4))^
		result: S4
		testing.expect_value(t, get_s4(obj, &result, 10), &result)
		testing.expect_value(t, result, S4{12})
	}
}

@(test)
odin_calls_cpp :: proc(t: ^testing.T) {
	check_object(t, com_cpp_object())
}

@(test)
cpp_calls_odin :: proc(t: ^testing.T) {
	obj := Odin_Com_Test{com = {&odin_vtable}}
	testing.expect_value(t, com_check_object(&obj), 0)
}

@(test)
odin_calls_odin :: proc(t: ^testing.T) {
	obj := Odin_Com_Test{com = {&odin_vtable}}
	check_object(t, &obj)
}
