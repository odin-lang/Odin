#+build i386
package test_internal

import "core:math/bits"
import "core:math/rand"
import "core:testing"

@(private="file")
I386_EDGES := [?]u32{0, 1, 2, 0x7F, 0x80, 0xFF, 0x7FFF, 0x8000, 0xFFFF, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFE, 0xFFFF_FFFF}

@(private="file")
i386_value :: proc(i: int) -> u32 {
	if i < len(I386_EDGES) {
		return I386_EDGES[i]
	}
	return rand.uint32()
}

@(test)
asm_i386_arithmetic :: proc(t: ^testing.T) {
	add32 :: asm(a, b: u32) -> (r: u32) { mov r, a; add r, b; }
	sub32 :: asm(a, b: u32) -> (r: u32) { mov r, a; sub r, b; }
	xor32 :: asm(a, b: u32) -> (r: u32) { mov r, a; xor r, b; }
	neg32 :: asm(a: u32) -> (r: u32) { mov r, a; neg r; }
	inc32 :: asm(a: u32) -> (r: u32) { mov r, a; inc r; }
	dec32 :: asm(a: u32) -> (r: u32) { mov r, a; dec r; }
	imul32 :: asm(a, b: i32) -> (r: i32) { mov r, a; imul r, b; }
	lea3 :: asm(a, b: u32) -> (r: u32) { lea r, [a + b*2 + 3]; }

	for i in 0 ..< 2000 {
		a, b := i386_value(i % 1000), i386_value(i / 1000 * 7 + i % 13)
		testing.expect_value(t, add32(a, b), a + b)
		testing.expect_value(t, sub32(a, b), a - b)
		testing.expect_value(t, xor32(a, b), a ~ b)
		testing.expect_value(t, neg32(a), -a)
		testing.expect_value(t, inc32(a), a + 1)
		testing.expect_value(t, dec32(a), a - 1)
		testing.expect_value(t, imul32(i32(a), i32(b)), i32(a) * i32(b))
		testing.expect_value(t, lea3(a, b), a + b * 2 + 3)
	}
}

@(test)
asm_i386_wide_multiply_divide :: proc(t: ^testing.T) {
	mul64 :: asm(a, b: u32) -> (lo: u32, hi: u32) [a -> lo = %eax, hi = %edx] { mul b; }
	mul_lo :: asm(a, b: u32) -> (lo: u32) [a -> lo = %eax] { mul b; }
	divmod :: asm(hi, lo, d: u32) -> (q: u32, r: u32) [lo -> q = %eax, hi -> r = %edx] { div d; }
	sign :: asm(a: i32) -> (r: i32) [a = %eax, r = %edx] { cdq; }

	for i in 0 ..< 2000 {
		a, b := i386_value(i % 1000), i386_value(i / 1000 * 5 + i % 11)
		wide := u64(a) * u64(b)
		lo, hi := mul64(a, b)
		testing.expect_value(t, lo, u32(wide))
		testing.expect_value(t, hi, u32(wide >> 32))
		testing.expect_value(t, mul_lo(a, b), a * b)
		testing.expect_value(t, sign(i32(a)), i32(a) >> 31)
		d := b | 1
		h := a % d
		n := u64(h) << 32 | u64(b)
		q, r := divmod(h, b, d)
		testing.expect_value(t, q, u32(n / u64(d)))
		testing.expect_value(t, r, u32(n % u64(d)))
	}
}

@(test)
asm_i386_bits :: proc(t: ^testing.T) {
	bsr32 :: asm(a: u32) -> (r: u32) { bsr r, a; }
	bsf32 :: asm(a: u32) -> (r: u32) { bsf r, a; }
	swap32 :: asm(a: u32) -> (r: u32) { mov r, a; bswap r; }
	rol5 :: asm(a: u32) -> (r: u32) { mov r, a; rol r, 5; }
	ror9 :: asm(a: u32) -> (r: u32) { mov r, a; ror r, 9; }
	shld8 :: asm(a, b: u32) -> (r: u32) { mov r, a; shld r, b, 8; }
	sx8 :: asm(a: i8) -> (r: i32) { movsx r, a; }
	sx16 :: asm(a: i16) -> (r: i32) { movsx r, a; }
	zx8 :: asm(a: u8) -> (r: u32) { movzx r, a; }
	zx16 :: asm(a: u16) -> (r: u32) { movzx r, a; }

	for i in 0 ..< 2000 {
		a, b := i386_value(i % 1000), i386_value(i / 1000 * 3 + i % 17)
		if a != 0 {
			testing.expect_value(t, bsr32(a), u32(31 - bits.count_leading_zeros(a)))
			testing.expect_value(t, bsf32(a), u32(bits.count_trailing_zeros(a)))
		}
		testing.expect_value(t, swap32(a), bits.byte_swap(a))
		testing.expect_value(t, rol5(a), bits.rotate_left32(a, 5))
		testing.expect_value(t, ror9(a), bits.rotate_left32(a, 32 - 9))
		testing.expect_value(t, shld8(a, b), a << 8 | b >> 24)
		testing.expect_value(t, sx8(i8(a)), i32(i8(a)))
		testing.expect_value(t, sx16(i16(a)), i32(i16(a)))
		testing.expect_value(t, zx8(u8(a)), u32(u8(a)))
		testing.expect_value(t, zx16(u16(a)), u32(u16(a)))
	}
}

@(test)
asm_i386_memory_and_stack :: proc(t: ^testing.T) {
	load :: asm(p: [^]u32, i: int) -> (r: u32) { mov r, [p + i*4]; }
	store :: asm(p: [^]u32, i: int, v: u32) { mov [p + i*4], v; }
	pushpop :: asm(a: u32) -> (r: u32) [#align_stack] { push a; pop r; }
	exchange :: asm(a, b: u32) -> (x: u32, y: u32) [a -> x, b -> y] { xchg x, y; }

	values: [64]u32
	for &v, i in values {
		v = i386_value(i)
	}
	for i in 0 ..< len(values) {
		testing.expect_value(t, load(raw_data(values[:]), i), values[i])
	}
	for i in 0 ..< len(values) {
		v := rand.uint32()
		store(raw_data(values[:]), i, v)
		testing.expect_value(t, values[i], v)
	}
	for i in 0 ..< 200 {
		a, b := i386_value(i), rand.uint32()
		testing.expect_value(t, pushpop(a), a)
		x, y := exchange(a, b)
		testing.expect_value(t, x, b)
		testing.expect_value(t, y, a)
	}
}

@(test)
asm_i386_att_spelling :: proc(t: ^testing.T) {
	fill :: asm(p: rawptr, v: u32, n: u32) [p = %edi, v = %eax, n = %ecx, #clobber %edi, #clobber %ecx, #clobber %flags, #clobber memory] {
		cld
		rep
		stosd
	}
	round32 :: asm(p: ^f32) [#clobber memory] { fld [p]:f32; fstp [p]:f32 }
	sub :: asm(p: ^f64, q: ^f64) [#clobber memory] { fld [p]:f64; fld [q]:f64; fsubp; fstp [p]:f64 }
	flags_width :: asm() -> (r: u32) [s: u32, #align_stack, #clobber %flags] { mov r, %esp; pushf; mov s, %esp; popf; sub r, s }
	frame_size :: asm() -> (r: u32) [s: u32, #align_stack, #preserve %ebp] { mov r, %esp; enter 32, 0; mov s, %esp; leave; sub r, s }

	buf: [6]u32
	fill(&buf[1], 0xA5A5_5A5A, 4)
	testing.expect_value(t, buf, [6]u32{0, 0xA5A5_5A5A, 0xA5A5_5A5A, 0xA5A5_5A5A, 0xA5A5_5A5A, 0})

	f := [2]f32{1.5, 7}
	round32(&f[0])
	testing.expect_value(t, f, [2]f32{1.5, 7})

	x, y := 10.0, 4.0
	sub(&x, &y)
	testing.expect_value(t, x, 6.0)

	testing.expect_value(t, flags_width(), u32(2))
	testing.expect_value(t, frame_size(), u32(36))
}
