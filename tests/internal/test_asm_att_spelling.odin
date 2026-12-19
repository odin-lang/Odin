#+build amd64
package test_internal

import "base:intrinsics"
import "core:testing"

@(test)
asm_string_ops :: proc(t: ^testing.T) {
	fill :: asm(p: rawptr, v: u32, n: u64) [p = %rdi, v = %eax, n = %rcx, #clobber %rdi, #clobber %rcx, #clobber %flags, #clobber memory] {
		cld
		rep
		stosd
	}
	fill_bytes :: asm(p: rawptr, v: u8, n: u64) [p = %rdi, v = %al, n = %rcx, #clobber %rdi, #clobber %rcx, #clobber %flags, #clobber memory] {
		cld
		rep
		stos
	}
	load :: asm(p: rawptr) -> (r: u32) [p = %rsi, r = %eax, #clobber %rsi, #clobber %flags] { cld; lodsd }
	load_byte :: asm(p: rawptr) -> (r: u8) [p = %rsi, r = %al, #clobber %rsi, #clobber %flags] { cld; lods }
	copy :: asm(d: rawptr, s: rawptr, n: u64) [d = %rdi, s = %rsi, n = %rcx, #clobber %rdi, #clobber %rsi, #clobber %rcx, #clobber %flags, #clobber memory] {
		cld
		rep
		movsd
	}
	find :: asm(p: rawptr, v: u32, n: u64) -> (left: u64) [p = %rdi, v = %eax, n -> left = %rcx, #clobber %rdi, #clobber %flags] {
		cld
		repne
		scasd
	}
	same :: asm(a: rawptr, b: rawptr, n: u64) -> (left: u64) [a = %rsi, b = %rdi, n -> left = %rcx, #clobber %rsi, #clobber %rdi, #clobber %flags] {
		cld
		rep
		cmpsd
	}

	buf: [6]u32
	fill(&buf[1], 0xA5A5_5A5A, 4)
	testing.expect_value(t, buf, [6]u32{0, 0xA5A5_5A5A, 0xA5A5_5A5A, 0xA5A5_5A5A, 0xA5A5_5A5A, 0})
	testing.expect_value(t, load(&buf[2]), u32(0xA5A5_5A5A))

	bytes: [6]u8
	fill_bytes(&bytes[1], 0x7E, 4)
	testing.expect_value(t, bytes, [6]u8{0, 0x7E, 0x7E, 0x7E, 0x7E, 0})
	testing.expect_value(t, load_byte(&bytes[1]), u8(0x7E))

	src := [4]u32{1, 2, 3, 4}
	dst: [5]u32
	copy(&dst[0], &src[0], 4)
	testing.expect_value(t, dst, [5]u32{1, 2, 3, 4, 0})
	testing.expect_value(t, find(&src[0], 3, 4), u64(1))
	other := [4]u32{1, 2, 9, 4}
	testing.expect_value(t, same(&src[0], &other[0], 4), u64(1))
}

@(test)
asm_x87_memory_widths :: proc(t: ^testing.T) {
	round32 :: asm(p: ^f32) [#clobber memory] { fld [p]:f32; fstp [p]:f32 }
	add64 :: asm(p: ^f64, q: ^f64) [#clobber memory] { fld [p]:f64; fadd [q]:f64; fstp [p]:f64 }
	round16 :: asm(p: ^i16) [#clobber memory] { fild [p]:i16; fistp [p]:i16 }
	sub :: asm(p: ^f64, q: ^f64) [#clobber memory] { fld [p]:f64; fld [q]:f64; fsubp; fstp [p]:f64 }
	subr :: asm(p: ^f64, q: ^f64) [#clobber memory] { fld [p]:f64; fld [q]:f64; fsubrp; fstp [p]:f64 }
	div :: asm(p: ^f64, q: ^f64) [#clobber memory] { fld [p]:f64; fld [q]:f64; fdivp; fstp [p]:f64 }
	divr :: asm(p: ^f64, q: ^f64) [#clobber memory] { fld [p]:f64; fld [q]:f64; fdivrp; fstp [p]:f64 }

	f := [2]f32{1.5, 7}
	round32(&f[0])
	testing.expect_value(t, f, [2]f32{1.5, 7})

	a, b := 2.25, 0.5
	add64(&a, &b)
	testing.expect_value(t, a, 2.75)

	n := [2]i16{-1234, 99}
	round16(&n[0])
	testing.expect_value(t, n, [2]i16{-1234, 99})

	x, y := 10.0, 4.0
	sub(&x, &y)
	testing.expect_value(t, x, 6.0)
	x = 10
	subr(&x, &y)
	testing.expect_value(t, x, -6.0)
	x = 10
	div(&x, &y)
	testing.expect_value(t, x, 2.5)
	x = 10
	divr(&x, &y)
	testing.expect_value(t, x, 0.4)
}

@(test)
asm_typed_vector_memory :: proc(t: ^testing.T) {
	load32 :: asm(p: ^f32) -> (r: f32) { movss r, [p]:f32 }
	add64 :: asm(p: ^f64, x: f64) -> (r: f64) { movsd r, x; addsd r, [p]:f64 }
	widen :: asm(p: ^f32) -> (r: f64) { cvtss2sd r, [p]:f32 }
	from32 :: asm(p: ^i32) -> (r: f64) { cvtsi2sd r, [p]:i32 }
	from64 :: asm(p: ^i64) -> (r: f64) { cvtsi2sd r, [p]:i64 }
	bits32 :: asm(p: ^u32) -> (r: f32) { movd r, [p]:u32 }
	bits64 :: asm(p: ^u64) -> (r: f64) { movq r, [p]:u64 }

	f: f32 = 3.5
	d := 1.25
	i: i32 = -7
	l: i64 = 1 << 40
	u: u32 = transmute(u32)f32(2)
	v: u64 = transmute(u64)f64(-3)
	testing.expect_value(t, load32(&f), f32(3.5))
	testing.expect_value(t, add64(&d, 2), 3.25)
	testing.expect_value(t, widen(&f), 3.5)
	testing.expect_value(t, from32(&i), -7.0)
	testing.expect_value(t, from64(&l), f64(1 << 40))
	testing.expect_value(t, bits32(&u), f32(2))
	testing.expect_value(t, bits64(&v), -3.0)
}

@(test)
asm_narrow_register_operands :: proc(t: ^testing.T) {
	crc_mem :: asm(p: ^u8, c: u32) -> (r: u32) { mov r, c; crc32 r, [p]:u8 }
	crc_reg :: asm(b: u8, c: u32) -> (r: u32) { mov r, c; crc32 r, b }
	insert_byte :: asm(v: #simd[16]u8, b: u8) -> (r: #simd[16]u8) { movdqa r, v; pinsrb r, b, 3 }
	extract_byte :: asm(v: #simd[16]u8) -> (r: u8) { pextrb r, v, 3 }

	for b in 0 ..< 256 {
		x := u8(b)
		testing.expect_value(t, crc_mem(&x, 0xFFFF_FFFF), crc_reg(x, 0xFFFF_FFFF))
	}

	v := insert_byte(#simd[16]u8{}, 0xC3)
	testing.expect_value(t, intrinsics.simd_extract(v, 3), u8(0xC3))
	testing.expect_value(t, extract_byte(v), u8(0xC3))
}

@(test)
asm_stack_widths :: proc(t: ^testing.T) {
	flags_width :: asm() -> (r: u64) [s: u64, #align_stack, #clobber %flags] { mov r, %rsp; pushf; mov s, %rsp; popf; sub r, s }
	frame_size :: asm() -> (r: u64) [s: u64, #align_stack, #preserve %rbp] { mov r, %rsp; enter 32, 0; mov s, %rsp; leave; sub r, s }

	testing.expect_value(t, flags_width(), u64(2))
	testing.expect_value(t, frame_size(), u64(40))
}
