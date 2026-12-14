package runtime

import "base:intrinsics"

@(private="file")
IS_WASM_ARCH :: ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32

@(private="file")
NEED_RUNTIME_FMA :: ODIN_NO_CRT || ODIN_OS == .Freestanding || (ODIN_OS != .Orca && IS_WASM_ARCH)

@(private="file")
NEED_RUNTIME_ROUND :: (ODIN_NO_CRT || ODIN_OS == .Freestanding) && !IS_WASM_ARCH

@(private="file")
_mul_u64_wide :: #force_inline proc "contextless" (a, b: u64) -> (hi, lo: u64) {
	a_lo := a & 0xFFFF_FFFF
	a_hi := a >> 32
	b_lo := b & 0xFFFF_FFFF
	b_hi := b >> 32

	p0 := a_lo * b_lo
	p1 := a_lo * b_hi
	p2 := a_hi * b_lo
	p3 := a_hi * b_hi

	mid := (p0 >> 32) + (p1 & 0xFFFF_FFFF) + (p2 & 0xFFFF_FFFF)
	lo = (p0 & 0xFFFF_FFFF) | (mid << 32)
	hi = p3 + (p1 >> 32) + (p2 >> 32) + (mid >> 32)
	return
}

@(private="file")
_add_u64_carry :: #force_inline proc "contextless" (a, b, carry_in: u64) -> (sum, carry_out: u64) {
	s0, c0 := intrinsics.overflow_add(a, b)
	s1, c1 := intrinsics.overflow_add(s0, carry_in)
	return s1, u64(c0) | u64(c1)
}

@(private="file")
_sub_u64_borrow :: #force_inline proc "contextless" (a, b, borrow_in: u64) -> (diff, borrow_out: u64) {
	d0, b0 := intrinsics.overflow_sub(a, b)
	d1, b1 := intrinsics.overflow_sub(d0, borrow_in)
	return d1, u64(b0) | u64(b1)
}

@(private)
_fma_f32 :: proc "contextless" (a, b, c: f32) -> f32 {
	p := f64(a) * f64(b)
	q := f64(c)
	s := p + q
	u := transmute(u64)s
	if ((u >> 52) & 0x7FF) == 0x7FF || s == 0 {
		return f32(s)
	}
	t := s - p
	e := (p - (s - t)) + (q - t)
	if e != 0 && (u & 1) == 0 {
		if (e > 0) == (s > 0) {
			u += 1
		} else {
			u -= 1
		}
		s = transmute(f64)u
	}
	return f32(s)
}

@(private)
_fma_f64 :: proc "contextless" (a, b, c: f64) -> f64 {
	SIGN_MASK :: u64(1) << 63
	EXP_MASK  :: u64(0x7FF)
	FRAC_MASK :: (u64(1) << 52) - 1
	IMP_BIT   :: u64(1) << 52

	ua := transmute(u64)a
	ub := transmute(u64)b
	uc := transmute(u64)c

	ea := i32((ua >> 52) & EXP_MASK)
	eb := i32((ub >> 52) & EXP_MASK)
	ec := i32((uc >> 52) & EXP_MASK)

	if ea == 0x7FF || eb == 0x7FF {
		return a * b + c
	}
	if ec == 0x7FF {
		return c + 0.0
	}

	ma := ua & FRAC_MASK
	mb := ub & FRAC_MASK
	mc := uc & FRAC_MASK

	a_zero := ea == 0 && ma == 0
	b_zero := eb == 0 && mb == 0
	c_zero := ec == 0 && mc == 0

	if a_zero || b_zero {
		if c_zero {
			return a * b + c
		}
		return c
	}
	if c_zero {
		return a * b
	}

	sa := ua >> 63
	sb := ub >> 63
	sc := uc >> 63

	exp_a, exp_b, exp_c: i32
	sig_a, sig_b, sig_c: u64

	if ea == 0 {
		sh := u32(intrinsics.count_leading_zeros(ma)) - 11
		sig_a = ma << sh
		exp_a = -1022 - i32(sh)
	} else {
		sig_a = IMP_BIT | ma
		exp_a = ea - 1023
	}

	if eb == 0 {
		sh := u32(intrinsics.count_leading_zeros(mb)) - 11
		sig_b = mb << sh
		exp_b = -1022 - i32(sh)
	} else {
		sig_b = IMP_BIT | mb
		exp_b = eb - 1023
	}

	if ec == 0 {
		sh := u32(intrinsics.count_leading_zeros(mc)) - 11
		sig_c = mc << sh
		exp_c = -1022 - i32(sh)
	} else {
		sig_c = IMP_BIT | mc
		exp_c = ec - 1023
	}

	p_hi, p_lo := _mul_u64_wide(sig_a, sig_b)
	p_sign := sa ~ sb
	p_exp := exp_a + exp_b

	if (p_hi & (u64(1) << 41)) != 0 {
		p_hi = (p_hi << 22) | (p_lo >> 42)
		p_lo = p_lo << 22
		p_exp += 1
	} else {
		p_hi = (p_hi << 23) | (p_lo >> 41)
		p_lo = p_lo << 23
	}

	c_hi := sig_c << 11
	c_lo := u64(0)

	a_sign, b_sign := p_sign, sc
	a_exp, b_exp := p_exp, exp_c
	a_hi, a_lo := p_hi, p_lo
	b_hi, b_lo := c_hi, c_lo

	if b_exp > a_exp || (b_exp == a_exp && (b_hi > a_hi || (b_hi == a_hi && b_lo > a_lo))) {
		a_sign, b_sign = b_sign, a_sign
		a_exp, b_exp = b_exp, a_exp
		a_hi, b_hi = b_hi, a_hi
		a_lo, b_lo = b_lo, a_lo
	}

	diff := a_exp - b_exp
	sticky := u64(0)
	if diff >= 128 {
		sticky = 1
		b_hi = 0
		b_lo = 0
	} else if diff >= 64 {
		s := u32(diff - 64)
		if b_lo != 0 || (s > 0 && (b_hi << (64 - s)) != 0) {
			sticky = 1
		}
		b_lo = b_hi >> s
		b_hi = 0
	} else if diff > 0 {
		s := u32(diff)
		if (b_lo << (64 - s)) != 0 {
			sticky = 1
		}
		b_lo = (b_lo >> s) | (b_hi << (64 - s))
		b_hi = b_hi >> s
	}

	r_sign := a_sign
	r_exp := a_exp
	r_hi, r_lo: u64

	if a_sign == b_sign {
		c0, c1: u64
		r_lo, c0 = _add_u64_carry(a_lo, b_lo, 0)
		r_hi, c1 = _add_u64_carry(a_hi, b_hi, c0)
		if c1 != 0 {
			sticky |= r_lo & 1
			r_lo = (r_lo >> 1) | (r_hi << 63)
			r_hi = SIGN_MASK | (r_hi >> 1)
			r_exp += 1
		}
	} else {
		bw0: u64
		r_lo, bw0 = _sub_u64_borrow(a_lo, b_lo, sticky)
		r_hi, _ = _sub_u64_borrow(a_hi, b_hi, bw0)
		if r_hi == 0 && r_lo == 0 && sticky == 0 {
			return 0.0
		}
		if r_hi != 0 {
			lz := i32(intrinsics.count_leading_zeros(r_hi))
			if lz > 0 {
				sh := u32(lz)
				r_hi = (r_hi << sh) | (r_lo >> (64 - sh))
				r_lo = r_lo << sh
				r_exp -= lz
			}
		} else {
			lz := i32(intrinsics.count_leading_zeros(r_lo))
			r_hi = r_lo << u32(lz)
			r_lo = 0
			r_exp -= 64 + lz
		}
	}

	r_lo |= sticky

	if r_exp >= -1022 {
		if r_exp > 1023 {
			return transmute(f64)((r_sign << 63) | (EXP_MASK << 52))
		}
		sig := r_hi >> 11
		rem := r_hi & 0x7FF
		round_bit := rem >> 10
		rest := (rem & 0x3FF) | r_lo
		if round_bit != 0 && (rest != 0 || (sig & 1) != 0) {
			sig += 1
			if sig == (u64(1) << 53) {
				sig >>= 1
				r_exp += 1
				if r_exp > 1023 {
					return transmute(f64)((r_sign << 63) | (EXP_MASK << 52))
				}
			}
		}
		return transmute(f64)((r_sign << 63) | (u64(r_exp + 1023) << 52) | (sig & FRAC_MASK))
	}

	shift := u32(-1022 - r_exp)
	if shift > 53 {
		return transmute(f64)(r_sign << 63)
	}

	k := 11 + shift
	sig, round_bit, rest: u64
	if k < 64 {
		sig = r_hi >> k
		round_bit = (r_hi >> (k - 1)) & 1
		rest = (r_hi & ((u64(1) << (k - 1)) - 1)) | r_lo
	} else {
		sig = 0
		round_bit = r_hi >> 63
		rest = (r_hi & ~SIGN_MASK) | r_lo
	}
	if round_bit != 0 && (rest != 0 || (sig & 1) != 0) {
		sig += 1
	}
	return transmute(f64)((r_sign << 63) | sig)
}

@(private)
_trunc_f32 :: proc "contextless" (x: f32) -> f32 {
	u := transmute(u32)x
	e := i32((u >> 23) & 0xFF) - 127
	if e >= 23 {
		return x
	}
	if e < 0 {
		return transmute(f32)(u & (u32(1) << 31))
	}
	mask := (u32(1) << u32(23 - e)) - 1
	return transmute(f32)(u &~ mask)
}

@(private)
_trunc_f64 :: proc "contextless" (x: f64) -> f64 {
	u := transmute(u64)x
	e := i32((u >> 52) & 0x7FF) - 1023
	if e >= 52 {
		return x
	}
	if e < 0 {
		return transmute(f64)(u & (u64(1) << 63))
	}
	mask := (u64(1) << u32(52 - e)) - 1
	return transmute(f64)(u &~ mask)
}

@(private)
_floor_f32 :: proc "contextless" (x: f32) -> f32 {
	u := transmute(u32)x
	e := i32((u >> 23) & 0xFF) - 127
	if e >= 23 {
		return x
	}
	t := _trunc_f32(x)
	if t > x {
		t -= 1.0
	}
	return t
}

@(private)
_floor_f64 :: proc "contextless" (x: f64) -> f64 {
	u := transmute(u64)x
	e := i32((u >> 52) & 0x7FF) - 1023
	if e >= 52 {
		return x
	}
	t := _trunc_f64(x)
	if t > x {
		t -= 1.0
	}
	return t
}

@(private)
_ceil_f32 :: proc "contextless" (x: f32) -> f32 {
	u := transmute(u32)x
	e := i32((u >> 23) & 0xFF) - 127
	if e >= 23 {
		return x
	}
	t := _trunc_f32(x)
	if t < x {
		t += 1.0
	}
	return t
}

@(private)
_ceil_f64 :: proc "contextless" (x: f64) -> f64 {
	u := transmute(u64)x
	e := i32((u >> 52) & 0x7FF) - 1023
	if e >= 52 {
		return x
	}
	t := _trunc_f64(x)
	if t < x {
		t += 1.0
	}
	return t
}

@(private)
_nearbyint_f32 :: proc "contextless" (x: f32) -> f32 {
	u := transmute(u32)x
	sign := u & (u32(1) << 31)
	ax := u &~ (u32(1) << 31)
	e := i32(ax >> 23) - 127
	if e >= 23 {
		return x
	}
	if ax <= 0x3F00_0000 {
		return transmute(f32)sign
	}
	if e < 0 {
		return transmute(f32)(sign | 0x3F80_0000)
	}
	frac_bits := u32(23 - e)
	half := u32(1) << (frac_bits - 1)
	mask := (u32(1) << frac_bits) - 1
	frac := u & mask
	int_bits := u &~ mask
	if frac > half || (frac == half && ((int_bits >> frac_bits) & 1) != 0) {
		int_bits += u32(1) << frac_bits
	}
	return transmute(f32)int_bits
}

@(private)
_nearbyint_f64 :: proc "contextless" (x: f64) -> f64 {
	u := transmute(u64)x
	sign := u & (u64(1) << 63)
	ax := u &~ (u64(1) << 63)
	e := i32(ax >> 52) - 1023
	if e >= 52 {
		return x
	}
	if ax <= 0x3FE0_0000_0000_0000 {
		return transmute(f64)sign
	}
	if e < 0 {
		return transmute(f64)(sign | 0x3FF0_0000_0000_0000)
	}
	frac_bits := u32(52 - e)
	half := u64(1) << (frac_bits - 1)
	mask := (u64(1) << frac_bits) - 1
	frac := u & mask
	int_bits := u &~ mask
	if frac > half || (frac == half && ((int_bits >> frac_bits) & 1) != 0) {
		int_bits += u64(1) << frac_bits
	}
	return transmute(f64)int_bits
}

when NEED_RUNTIME_FMA {
	@(link_name="fmaf", linkage=RUNTIME_LINKAGE, require)
	_runtime_fmaf :: proc "c" (a, b, c: f32) -> f32 {
		return _fma_f32(a, b, c)
	}

	@(link_name="fma", linkage=RUNTIME_LINKAGE, require)
	_runtime_fma :: proc "c" (a, b, c: f64) -> f64 {
		return _fma_f64(a, b, c)
	}
}

when NEED_RUNTIME_ROUND {
	@(link_name="truncf", linkage=RUNTIME_LINKAGE, require)
	_runtime_truncf :: proc "c" (x: f32) -> f32 {
		return _trunc_f32(x)
	}

	@(link_name="trunc", linkage=RUNTIME_LINKAGE, require)
	_runtime_trunc :: proc "c" (x: f64) -> f64 {
		return _trunc_f64(x)
	}

	@(link_name="floorf", linkage=RUNTIME_LINKAGE, require)
	_runtime_floorf :: proc "c" (x: f32) -> f32 {
		return _floor_f32(x)
	}

	@(link_name="floor", linkage=RUNTIME_LINKAGE, require)
	_runtime_floor :: proc "c" (x: f64) -> f64 {
		return _floor_f64(x)
	}

	@(link_name="ceilf", linkage=RUNTIME_LINKAGE, require)
	_runtime_ceilf :: proc "c" (x: f32) -> f32 {
		return _ceil_f32(x)
	}

	@(link_name="ceil", linkage=RUNTIME_LINKAGE, require)
	_runtime_ceil :: proc "c" (x: f64) -> f64 {
		return _ceil_f64(x)
	}

	@(link_name="nearbyintf", linkage=RUNTIME_LINKAGE, require)
	_runtime_nearbyintf :: proc "c" (x: f32) -> f32 {
		return _nearbyint_f32(x)
	}

	@(link_name="nearbyint", linkage=RUNTIME_LINKAGE, require)
	_runtime_nearbyint :: proc "c" (x: f64) -> f64 {
		return _nearbyint_f64(x)
	}
}
