#+private
package math

import "base:intrinsics"

HAS_HW_FMA :: ODIN_ARCH == .arm64 || ((ODIN_ARCH == .amd64 || ODIN_ARCH == .i386) && intrinsics.has_target_feature("fma"))

@(require_results)
_fma_f64 :: #force_inline proc "contextless" (a, b, c: f64) -> f64 {
	when HAS_HW_FMA {
		return intrinsics.fused_mul_add(a, b, c)
	} else {
		return a * b + c
	}
}

@(require_results)
_two_sum :: #force_inline proc "contextless" (a, b: f64) -> (hi, lo: f64) {
	hi = a + b
	v := hi - a
	lo = (a - (hi - v)) + (b - v)
	return
}

@(require_results)
_two_prod :: #force_inline proc "contextless" (a, b: f64) -> (hi, lo: f64) {
	when HAS_HW_FMA {
		hi = a * b
		lo = intrinsics.fused_mul_add(a, b, -hi)
		return
	} else {
		hi = a * b
		ca := DEKKER_SPLIT * a
		a_hi := ca - (ca - a)
		a_lo := a - a_hi
		cb := DEKKER_SPLIT * b
		b_hi := cb - (cb - b)
		b_lo := b - b_hi
		lo = ((a_hi * b_hi - hi) + a_hi * b_lo + a_lo * b_hi) + a_lo * b_lo
		return
	}
}

@(require_results)
_sin_poly_f64 :: #force_inline proc "contextless" (r, c: f64) -> f64 {
	r2 := r * r
	r4 := r2 * r2
	r8 := r4 * r4
	p0 := _fma_f64(r2, SIN_C2, SIN_C1)
	p1 := _fma_f64(r2, SIN_C4, SIN_C3)
	p2 := _fma_f64(r2, SIN_C6, SIN_C5)
	p := _fma_f64(r8, p2, _fma_f64(r4, p1, p0))
	return r + (c + r * (_fma_f64(r2, p, -0.5 * r * c)))
}

@(require_results)
_cos_poly_f64 :: #force_inline proc "contextless" (r, c: f64) -> f64 {
	r2 := r * r
	r4 := r2 * r2
	r8 := r4 * r4
	p0 := _fma_f64(r2, COS_C2, COS_C1)
	p1 := _fma_f64(r2, COS_C4, COS_C3)
	p2 := _fma_f64(r2, COS_C6, COS_C5)
	p := _fma_f64(r8, p2, _fma_f64(r4, p1, p0))
	hz := 0.5 * r2
	w := 1.0 - hz
	return w + (((1.0 - w) - hz) + (_fma_f64(r4, p, -r * c)))
}

@(require_results)
_trig_reduce_pi2_f64 :: proc "contextless" (x: f64) -> (q: u64, r, c: f64) #no_bounds_check {
	if x < CODY_WAITE_LIMIT {
		kd := x * INV_PI2 + SHIFTER
		k := transmute(i64)kd - transmute(i64)f64(SHIFTER)
		kf := kd - SHIFTER
		q = u64(k) & 3
		r1 := x - kf * PI2_1
		t := kf * PI2_2
		r2 := r1 - t
		c1 := (r1 - r2) - t
		t3 := kf * PI2_3
		r = r2 - t3
		c = ((r2 - r) - t3) + c1
		if abs(r) >= CODY_WAITE_CANCEL_THRESHOLD {
			return
		}
	}
	return _payne_hanek_pi2_f64(x)
}

@(require_results)
_payne_hanek_pi2_f64 :: proc "contextless" (x: f64) -> (q: u64, r, c: f64) #no_bounds_check {
	bits := transmute(u64)x
	exp := int((bits >> 52) & 0x7ff) - 1023
	sig := (bits & ((1 << 52) - 1)) | (1 << 52)

	pos := uint(exp + 10)
	idx := pos >> 6
	bit := pos & 63

	w0, w1, w2: u64
	if bit == 0 {
		w0 = INV_PI2_WORDS[idx]
		w1 = INV_PI2_WORDS[idx + 1]
		w2 = INV_PI2_WORDS[idx + 2]
	} else {
		rb := 64 - bit
		w0 = (INV_PI2_WORDS[idx] << bit) | (INV_PI2_WORDS[idx + 1] >> rb)
		w1 = (INV_PI2_WORDS[idx + 1] << bit) | (INV_PI2_WORDS[idx + 2] >> rb)
		w2 = (INV_PI2_WORDS[idx + 2] << bit) | (INV_PI2_WORDS[idx + 3] >> rb)
	}

	p2 := u128(sig) * u128(w2)
	p1 := u128(sig) * u128(w1)
	p0 := sig * w0
	lo_sum := u128(u64(p2 >> 64)) + u128(u64(p1))
	lo := u64(lo_sum)
	hi := p0 + u64(p1 >> 64) + u64(lo_sum >> 64)

	q = hi >> 62
	frac := (u128(hi) << 64 | u128(lo)) << 2
	neg := (frac >> 127) != 0
	if neg {
		q = (q + 1) & 3
		frac = ~frac + 1
	}

	f1 := u64(frac >> 64)
	f0 := u64(frac)
	prod := u128(f1) * u128(PI2_U64_HI) + ((u128(f1) * u128(PI2_U64_LO)) >> 64) + ((u128(f0) * u128(PI2_U64_HI)) >> 64)
	if prod == 0 {
		return q, 0, 0
	}
	lz := uint(intrinsics.count_leading_zeros(prod))
	prod <<= lz

	r = f64(u64(prod >> 75)) * transmute(f64)(u64(1023 - 52 - int(lz)) << 52)
	c = f64(u64((prod >> 22) & ((1 << 53) - 1))) * transmute(f64)(u64(1023 - 105 - int(lz)) << 52)
	if neg {
		r = -r
		c = -c
	}
	return
}

@(require_results)
_exp_dd_f64 :: proc "contextless" (x_hi, x_lo: f64) -> f64 #no_bounds_check {
	if is_nan(x_hi) {
		return x_hi
	}
	if x_hi > 710.0 {
		return inf_f64(1)
	}
	if x_hi < -746.0 {
		return 0.0
	}

	kd := x_hi * INV_LN2_64 + SHIFTER
	k := transmute(i64)kd - transmute(i64)f64(SHIFTER)
	kf := kd - SHIFTER

	r1 := x_hi - kf * LN2_64_HI
	r := (r1 - kf * LN2_64_LO) + x_lo
	r2 := r * r
	p := r + r2 * _fma_f64(r2, _fma_f64(r, EXP_C5, _fma_f64(r2, EXP_C6, EXP_C4)), _fma_f64(r, EXP_C3, EXP_C2))

	j := u64(k) & 63
	m := k >> 6
	t := EXP_TAB[j]

	if u64(m + 1021) <= 2043 {
		scale := transmute(f64)(u64(m + 1023) << 52)
		return (t.hi + (t.lo + t.hi * p)) * scale
	}

	if m > 1022 {
		m2 := m - 1022
		if m2 > 1023 {
			return inf_f64(1)
		}
		s1 := transmute(f64)(u64(1022 + 1023) << 52)
		s2 := transmute(f64)(u64(m2 + 1023) << 52)
		return ((t.hi + (t.lo + t.hi * p)) * s2) * s1
	}

	if m < -1076 {
		return 0.0
	}
	s1 := transmute(f64)(u64(m + 54 + 1023) << 52)
	hi := t.hi * s1
	lo := (t.lo + t.hi * p) * s1
	return (hi + lo) * TWO_POW_NEG_54
}

@(require_results)
_log_dd_f64 :: proc "contextless" (x: f64) -> (hi, lo: f64) #no_bounds_check {
	bits := transmute(u64)x
	e: i64 = 0
	if bits < (1 << 52) {
		bits = transmute(u64)(x * TWO_POW_54)
		e = -54
	}
	e += i64((bits >> 52) & 0x7ff) - 1023
	mant_bits := (bits & ((1 << 52) - 1)) | (1023 << 52)
	m := transmute(f64)mant_bits

	j := ((mant_bits & ((1 << 52) - 1)) + (1 << 44)) >> 45
	if j == 128 {
		j = 0
		e += 1
		m *= 0.5
	}
	c := 1.0 + f64(j) * LOG_TABLE_STEP
	d := m - c
	ent := LOG_TAB[j]

	u_hi := d * ent.inv_c
	uc_hi, uc_lo := _two_prod(u_hi, c)
	u_lo := ((d - uc_hi) - uc_lo) * ent.inv_c

	u2_hi, u2_lo := _two_prod(u_hi, u_hi)
	u2 := u2_hi
	poly := u2 * u_hi * _fma_f64(u2, _fma_f64(u_hi, LOG_C6, _fma_f64(u2, LOG_C7, LOG_C5)), _fma_f64(u_hi, LOG_C4, LOG_C3))

	ef := f64(e)
	s_hi, s_lo := _two_sum(ef * POW_LN2_HI, ent.ln_hi)
	s_lo += ef * POW_LN2_LO + ent.ln_lo

	t_hi, t_lo := _two_sum(s_hi, u_hi)
	t_lo += s_lo + u_lo

	h_hi, h_lo := _two_sum(t_hi, -0.5 * u2_hi)
	h_lo += t_lo - 0.5 * u2_lo - u_hi * u_lo + poly

	hi = h_hi + h_lo
	lo = (h_hi - hi) + h_lo
	return
}

@(require_results)
_int_kind_f64 :: proc "contextless" (y: f64) -> int {
	ay := abs(y)
	if ay >= TWO_POW_53 {
		return 2
	}
	if ay >= TWO_POW_52 {
		return 1 if (transmute(u64)ay & 1) != 0 else 2
	}
	iy := u64(ay)
	if f64(iy) != ay {
		return 0
	}
	return 1 if (iy & 1) != 0 else 2
}

@(require_results)
_is_odd_int_f64 :: proc "contextless" (y: f64) -> bool {
	return _int_kind_f64(y) == 1
}

Exp_Entry :: struct {
	hi, lo: f64,
}

Log_Entry :: struct {
	inv_c, ln_hi, ln_lo: f64,
}

PI_OVER_4                   :: 0h3fe921fb54442d18 // pi / 4: fast-path bound without range reduction
TRIG_TINY_THRESHOLD         :: 0h3e40000000000000 // 2^-27: below this, sin(x) == x and cos(x) == 1
CODY_WAITE_LIMIT            :: 0h4130000000000000 // 2^20: Cody-Waite bound before Payne-Hanek fallback
CODY_WAITE_CANCEL_THRESHOLD :: 0h3eb0c6f7a0b5ed8d // 1e-6: near-zero reduced |r| fallback to Payne-Hanek
POW_LARGE_EXP_THRESHOLD     :: 0h43f0000000000000 // 2^64: for |x| != 1 and |y| > 2^64, x^y overflows or underflows
DEKKER_SPLIT                :: 0h41a0000002000000 // 2^27 + 1: Veltkamp splitting factor for Dekker TwoProd
SHIFTER                     :: 0h4338000000000000 // 1.5 * 2^52: IEEE-754 round-to-nearest integer shifter
TWO_POW_52                  :: 0h4330000000000000 // 2^52: all f64 >= 2^52 are integers (LSB is parity)
TWO_POW_53                  :: 0h4340000000000000 // 2^53: all f64 >= 2^53 are even integers
TWO_POW_54                  :: 0h4350000000000000 // 2^54: subnormal normalization factor for log
TWO_POW_NEG_54              :: 0h3c90000000000000 // 2^-54: subnormal rescaling factor for exp
LOG_TABLE_STEP              :: 0h3f80000000000000 // 1 / 128 (2^-7): spacing of LOG_TAB centers c_j = 1 + j/128

INV_PI2 :: 0h3fe45f306dc9c883 // 2 / pi
PI2_1   :: 0h3ff921fb54000000 // pi / 2 (part 1 of 3)
PI2_2   :: 0h3e110b4611000000 // pi / 2 (part 2 of 3)
PI2_3      :: 0h3c44c4c6628b80dc // pi / 2 (part 3 of 3)
PI2_U64_HI :: u64(0xc90fdaa22168c234) // pi / 2 fixed-point Q1.127 (hi 64 bits)
PI2_U64_LO :: u64(0xc4c6628b80dc1cd1) // pi / 2 fixed-point Q1.127 (lo 64 bits)

SIN_C1 :: 0hbfc5555555555555
SIN_C2 :: 0h3f81111111110bb3
SIN_C3 :: 0hbf2a01a019e83e30
SIN_C4 :: 0h3ec71de3796c9c41
SIN_C5 :: 0hbe5ae600b3db902b
SIN_C6 :: 0h3de5e0b2d1aacbc5

COS_C1 :: 0h3fa5555555555555
COS_C2 :: 0hbf56c16c16c16967
COS_C3 :: 0h3efa01a019f4ec90
COS_C4 :: 0hbe927e4fa17f65f2
COS_C5 :: 0h3e21eeb69037a64a
COS_C6 :: 0hbda907db46c8b550

INV_LN2_64 :: 0h40571547652b82fe // 64 / ln(2)
LN2_64_HI  :: 0h3f862e42fee00000 // ln(2) / 64 (hi)
LN2_64_LO  :: 0h3d8a39ef35793c76 // ln(2) / 64 (lo)

EXP_C2 :: 0h3fe0000000000000
EXP_C3 :: 0h3fc5555555555555
EXP_C4 :: 0h3fa5555555555555
EXP_C5 :: 0h3f81111111111111
EXP_C6 :: 0h3f56c16c16c16c17

POW_LN2_HI :: 0h3fe62e42fefa3800 // ln(2) (hi)
POW_LN2_LO :: 0h3d2ef35793c76730 // ln(2) (lo)

LOG_C3 :: 0h3fd5555555555555
LOG_C4 :: 0hbfd0000000000000
LOG_C5 :: 0h3fc999999999999a
LOG_C6 :: 0hbfc5555555555555
LOG_C7 :: 0h3fc2492492492492

@(rodata)
INV_PI2_WORDS := [21]u64{
	0x0000000000000000,
	0xa2f9836e4e441529,
	0xfc2757d1f534ddc0,
	0xdb6295993c439041,
	0xfe5163abdebbc561,
	0xb7246e3a424dd2e0,
	0x06492eea09d1921c,
	0xfe1deb1cb129a73e,
	0xe88235f52ebb4484,
	0xe99c7026b45f7e41,
	0x3991d639835339f4,
	0x9c845f8bbdf9283b,
	0x1ff897ffde05980f,
	0xef2f118b5a0a6d1f,
	0x6d367ecf27cb09b7,
	0x4f463f669e5fea2d,
	0x7527bac7ebe5f17b,
	0x3d0739f78a5292ea,
	0x6bfb5fb11f8d5d08,
	0x56033046fc7b6bab,
	0xf0cfbc209af4361d,
}

@(rodata)
EXP_TAB := [64]Exp_Entry{
	{0h3ff0000000000000, 0h0000000000000000},
	{0h3ff02c9a3e778061, 0hbc719083535b085d},
	{0h3ff059b0d3158574, 0h3c8d73e2a475b465},
	{0h3ff0874518759bc8, 0h3c6186be4bb284ff},
	{0h3ff0b5586cf9890f, 0h3c98a62e4adc610b},
	{0h3ff0e3ec32d3d1a2, 0h3c403a1727c57b53},
	{0h3ff11301d0125b51, 0hbc96c51039449b3a},
	{0h3ff1429aaea92de0, 0hbc932fbf9af1369e},
	{0h3ff172b83c7d517b, 0hbc819041b9d78a76},
	{0h3ff1a35beb6fcb75, 0h3c8e5b4c7b4968e4},
	{0h3ff1d4873168b9aa, 0h3c9e016e00a2643c},
	{0h3ff2063b88628cd6, 0h3c8dc775814a8495},
	{0h3ff2387a6e756238, 0h3c99b07eb6c70573},
	{0h3ff26b4565e27cdd, 0h3c82bd339940e9d9},
	{0h3ff29e9df51fdee1, 0h3c8612e8afad1255},
	{0h3ff2d285a6e4030b, 0h3c90024754db41d5},
	{0h3ff306fe0a31b715, 0h3c86f46ad23182e4},
	{0h3ff33c08b26416ff, 0h3c932721843659a6},
	{0h3ff371a7373aa9cb, 0hbc963aeabf42eae2},
	{0h3ff3a7db34e59ff7, 0hbc75e436d661f5e3},
	{0h3ff3dea64c123422, 0h3c8ada0911f09ebc},
	{0h3ff4160a21f72e2a, 0hbc5ef3691c309278},
	{0h3ff44e086061892d, 0h3c489b7a04ef80d0},
	{0h3ff486a2b5c13cd0, 0h3c73c1a3b69062f0},
	{0h3ff4bfdad5362a27, 0h3c7d4397afec42e2},
	{0h3ff4f9b2769d2ca7, 0hbc94b309d25957e3},
	{0h3ff5342b569d4f82, 0hbc807abe1db13cad},
	{0h3ff56f4736b527da, 0h3c99bb2c011d93ad},
	{0h3ff5ab07dd485429, 0h3c96324c054647ad},
	{0h3ff5e76f15ad2148, 0h3c9ba6f93080e65e},
	{0h3ff6247eb03a5585, 0hbc9383c17e40b497},
	{0h3ff6623882552225, 0hbc9bb60987591c34},
	{0h3ff6a09e667f3bcd, 0hbc9bdd3413b26456},
	{0h3ff6dfb23c651a2f, 0hbc6bbe3a683c88ab},
	{0h3ff71f75e8ec5f74, 0hbc816e4786887a99},
	{0h3ff75feb564267c9, 0hbc90245957316dd3},
	{0h3ff7a11473eb0187, 0hbc841577ee04992f},
	{0h3ff7e2f336cf4e62, 0h3c705d02ba15797e},
	{0h3ff82589994cce13, 0hbc9d4c1dd41532d8},
	{0h3ff868d99b4492ed, 0hbc9fc6f89bd4f6ba},
	{0h3ff8ace5422aa0db, 0h3c96e9f156864b27},
	{0h3ff8f1ae99157736, 0h3c85cc13a2e3976c},
	{0h3ff93737b0cdc5e5, 0hbc675fc781b57ebc},
	{0h3ff97d829fde4e50, 0hbc9d185b7c1b85d1},
	{0h3ff9c49182a3f090, 0h3c7c7c46b071f2be},
	{0h3ffa0c667b5de565, 0hbc9359495d1cd533},
	{0h3ffa5503b23e255d, 0hbc9d2f6edb8d41e1},
	{0h3ffa9e6b5579fdbf, 0h3c90fac90ef7fd31},
	{0h3ffae89f995ad3ad, 0h3c97a1cd345dcc81},
	{0h3ffb33a2b84f15fb, 0hbc62805e3084d708},
	{0h3ffb7f76f2fb5e47, 0hbc75584f7e54ac3b},
	{0h3ffbcc1e904bc1d2, 0h3c823dd07a2d9e84},
	{0h3ffc199bdd85529c, 0h3c811065895048dd},
	{0h3ffc67f12e57d14b, 0h3c92884dff483cad},
	{0h3ffcb720dcef9069, 0h3c7503cbd1e949db},
	{0h3ffd072d4a07897c, 0hbc9cbc3743797a9c},
	{0h3ffd5818dcfba487, 0h3c82ed02d75b3707},
	{0h3ffda9e603db3285, 0h3c9c2300696db532},
	{0h3ffdfc97337b9b5f, 0hbc91a5cd4f184b5c},
	{0h3ffe502ee78b3ff6, 0h3c839e8980a9cc8f},
	{0h3ffea4afa2a490da, 0hbc9e9c23179c2893},
	{0h3ffefa1bee615a27, 0h3c9dc7f486a4b6b0},
	{0h3fff50765b6e4540, 0h3c99d3e12dd8a18b},
	{0h3fffa7c1819e90d8, 0h3c874853f3a5931e},
}

@(rodata)
LOG_TAB := [128]Log_Entry{
	{0h3ff0000000000000, 0h0000000000000000, 0h0000000000000000},
	{0h3fefc07f01fc07f0, 0h3f7fe02a6b106789, 0hbbce44b7e3711ebf},
	{0h3fef81f81f81f820, 0h3f8fc0a8b0fc03e4, 0hbc183092c59642a1},
	{0h3fef44659e4a4271, 0h3f97b91b07d5b11b, 0hbc35b602ace3a510},
	{0h3fef07c1f07c1f08, 0h3f9f829b0e783300, 0h3c333e3f04f1ef23},
	{0h3feecc07b301ecc0, 0h3fa39e87b9febd60, 0hbc45bfa937f551bb},
	{0h3fee9131abf0b767, 0h3fa77458f632dcfc, 0h3c418d3ca87b9296},
	{0h3fee573ac901e574, 0h3fab42dd711971bf, 0hbc3eb9759c130499},
	{0h3fee1e1e1e1e1e1e, 0h3faf0a30c01162a6, 0h3c485f325c5bbacd},
	{0h3fede5d6e3f8868a, 0h3fb16536eea37ae1, 0hbc379da3e8c22cda},
	{0h3fedae6076b981db, 0h3fb341d7961bd1d1, 0hbc5b599f227becbb},
	{0h3fed77b654b82c34, 0h3fb51b073f06183f, 0h3c5a49e39a1a8be4},
	{0h3fed41d41d41d41d, 0h3fb6f0d28ae56b4c, 0hbc5906d99184b992},
	{0h3fed0cb58f6ec074, 0h3fb8c345d6319b21, 0hbc24a697ab3424a9},
	{0h3fecd85689039b0b, 0h3fba926d3a4ad563, 0h3c5942f48aa70ea9},
	{0h3feca4b3055ee191, 0h3fbc5e548f5bc743, 0h3c35d617ef8161b1},
	{0h3fec71c71c71c71c, 0h3fbe27076e2af2e6, 0hbc361578001e0162},
	{0h3fec3f8f01c3f8f0, 0h3fbfec9131dbeabb, 0hbc55746b9981b36c},
	{0h3fec0e070381c0e0, 0h3fc0d77e7cd08e59, 0h3c69a5dc5e9030ac},
	{0h3febdd2b899406f7, 0h3fc1b72ad52f67a0, 0h3c5483023472cd74},
	{0h3febacf914c1bad0, 0h3fc29552f81ff523, 0h3c6301771c407dbf},
	{0h3feb7d6c3dda338b, 0h3fc371fc201e8f74, 0h3c5de6cb62af18a0},
	{0h3feb4e81b4e81b4f, 0h3fc44d2b6ccb7d1e, 0h3c69f4f6543e1f88},
	{0h3feb2036406c80d9, 0h3fc526e5e3a1b438, 0hbc6746ff8a470d3a},
	{0h3feaf286bca1af28, 0h3fc5ff3070a793d4, 0hbc5bc60efafc6f6e},
	{0h3feac5701ac5701b, 0h3fc6d60fe719d21d, 0hbc6caae268ecd179},
	{0h3fea98ef606a63be, 0h3fc7ab890210d909, 0h3c4be36b2d6a0608},
	{0h3fea6d01a6d01a6d, 0h3fc87fa06520c911, 0hbc6bf7fdbfa08d9a},
	{0h3fea41a41a41a41a, 0h3fc9525a9cf456b4, 0h3c6d904c1d4e2e26},
	{0h3fea16d3f97a4b02, 0h3fca23bc1fe2b563, 0h3c493711b07a998c},
	{0h3fe9ec8e951033d9, 0h3fcaf3c94e80bff3, 0hbc5398cff3641985},
	{0h3fe9c2d14ee4a102, 0h3fcbc286742d8cd6, 0h3c54fce744870f55},
	{0h3fe999999999999a, 0h3fcc8ff7c79a9a22, 0hbc64f689f8434012},
	{0h3fe970e4f80cb872, 0h3fcd5c216b4fbb91, 0h3c66e443597e4d40},
	{0h3fe948b0fcd6e9e0, 0h3fce27076e2af2e6, 0hbc461578001e0162},
	{0h3fe920fb49d0e229, 0h3fcef0adcbdc5936, 0h3c648637950dc20d},
	{0h3fe8f9c18f9c18fa, 0h3fcfb9186d5e3e2b, 0hbc6caaae64f21acb},
	{0h3fe8d3018d3018d3, 0h3fd0402594b4d041, 0hbc628ec217a5022d},
	{0h3fe8acb90f6bf3aa, 0h3fd0a324e27390e3, 0h3c77dcfde8061c03},
	{0h3fe886e5f0abb04a, 0h3fd1058bf9ae4ad5, 0h3c589fa0ab4cb31d},
	{0h3fe8618618618618, 0h3fd1675cababa60e, 0h3c2ce63eab883717},
	{0h3fe83c977ab2bedd, 0h3fd1c898c16999fb, 0hbc30e5c62aff1c44},
	{0h3fe8181818181818, 0h3fd22941fbcf7966, 0hbc776f5eb09628af},
	{0h3fe7f405fd017f40, 0h3fd2895a13de86a3, 0h3c77ad24c13f040e},
	{0h3fe7d05f417d05f4, 0h3fd2e8e2bae11d31, 0hbc78f4cdb95ebdf9},
	{0h3fe7ad2208e0ecc3, 0h3fd347dd9a987d55, 0hbc64dd4c580919f8},
	{0h3fe78a4c8178a4c8, 0h3fd3a64c556945ea, 0hbc6c68651945f97c},
	{0h3fe767dce434a9b1, 0h3fd404308686a7e4, 0hbc70bcfb6082ce6d},
	{0h3fe745d1745d1746, 0h3fd4618bc21c5ec2, 0h3c7f42decdeccf1d},
	{0h3fe724287f46debc, 0h3fd4be5f957778a1, 0hbc6259b35b04813d},
	{0h3fe702e05c0b8170, 0h3fd51aad872df82d, 0h3c43927ac19f55e3},
	{0h3fe6e1f76b4337c7, 0h3fd5767717455a6c, 0h3c7526adb283660c},
	{0h3fe6c16c16c16c17, 0h3fd5d1bdbf5809ca, 0h3c74236383dc7fe1},
	{0h3fe6a13cd1537290, 0h3fd62c82f2b9c795, 0h3c67b7af915300e5},
	{0h3fe6816816816817, 0h3fd686c81e9b14af, 0hbc6ddea0f7f58e3d},
	{0h3fe661ec6a5122f9, 0h3fd6e08eaa2ba1e4, 0hbc7cfb1b39ca3a0f},
	{0h3fe642c8590b2164, 0h3fd739d7f6bbd007, 0hbc78c76ceb014b04},
	{0h3fe623fa77016240, 0h3fd792a55fdd47a2, 0h3c7f057691fe9ed7},
	{0h3fe6058160581606, 0h3fd7eaf83b82afc3, 0h3c792ce979ed2950},
	{0h3fe5e75bb8d015e7, 0h3fd842d1da1e8b17, 0h3c724ec519784676},
	{0h3fe5c9882b931057, 0h3fd89a3386c1425b, 0hbc729639dfbbf0fb},
	{0h3fe5ac056b015ac0, 0h3fd8f11e873662c7, 0h3c7f85da755a61a3},
	{0h3fe58ed2308158ed, 0h3fd947941c2116fb, 0hbc716cc8bae0bbe4},
	{0h3fe571ed3c506b3a, 0h3fd99d958117e08b, 0hbc6a2b6889dc3e72},
	{0h3fe5555555555555, 0h3fd9f323ecbf984c, 0hbc4a92e513217f5c},
	{0h3fe5390948f40feb, 0h3fda484090e5bb0a, 0h3c65fe535b875a75},
	{0h3fe51d07eae2f815, 0h3fda9cec9a9a084a, 0hbc7cadec02b436af},
	{0h3fe5015015015015, 0h3fdaf1293247786b, 0h3c5133844a15dc28},
	{0h3fe4e5e0a72f0539, 0h3fdb44f77bcc8f63, 0hbc7cd04495459c78},
	{0h3fe4cab88725af6e, 0h3fdb9858969310fb, 0h3c7663ec53e23bc4},
	{0h3fe4afd6a052bf5b, 0h3fdbeb4d9da71b7c, 0hbc40f3c590a887ca},
	{0h3fe49539e3b2d067, 0h3fdc3dd7a7cdad4d, 0h3c7cecf052dea69b},
	{0h3fe47ae147ae147b, 0h3fdc8ff7c79a9a22, 0hbc74f689f8434012},
	{0h3fe460cbc7f5cf9a, 0h3fdce1af0b85f3eb, 0h3c7edf4af2ab4267},
	{0h3fe446f86562d9fb, 0h3fdd32fe7e00ebd5, 0h3c7877b232fafa37},
	{0h3fe42d6625d51f87, 0h3fdd83e7258a2f3e, 0h3c741456e8bb2511},
	{0h3fe4141414141414, 0h3fddd46a04c1c4a1, 0hbc70467656d8b892},
	{0h3fe3fb013fb013fb, 0h3fde24881a7c6c26, 0h3c5cbd8f45954a46},
	{0h3fe3e22cbce4a902, 0h3fde744261d68788, 0hbc5c825c90c344b9},
	{0h3fe3c995a47babe7, 0h3fdec399d2468cc0, 0h3c575cee53f35397},
	{0h3fe3b13b13b13b14, 0h3fdf128f5faf06ed, 0hbc7328df13bb38c3},
	{0h3fe3991c2c187f63, 0h3fdf6123fa7028ac, 0h3c78515b0f2db341},
	{0h3fe3813813813814, 0h3fdfaf588f78f31f, 0hbc6328260d8abca0},
	{0h3fe3698df3de0748, 0h3fdffd2e0857f498, 0h3c7565f40d9321af},
	{0h3fe3521cfb2b78c1, 0h3fe02552a5a5d0ff, 0hbc7cb1cb51408c00},
	{0h3fe33ae45b57bcb2, 0h3fe04bdf9da926d2, 0h3c897f304022c9df},
	{0h3fe323e34a2b10bf, 0h3fe0723e5c1cdf40, 0h3c8395e58e2445bb},
	{0h3fe30d190130d190, 0h3fe0986f4f573521, 0hbc81b8095ac02f01},
	{0h3fe2f684bda12f68, 0h3fe0be72e4252a83, 0hbc8259da11330801},
	{0h3fe2e025c04b8097, 0h3fe0e44985d1cc8c, 0hbc522a3442d2d384},
	{0h3fe2c9fb4d812ca0, 0h3fe109f39e2d4c97, 0hbc30e09b27a4373a},
	{0h3fe2b404ad012b40, 0h3fe12f719593efbc, 0h3c84c048c671f435},
	{0h3fe29e4129e4129e, 0h3fe154c3d2f4d5ea, 0hbc859c33171a6876},
	{0h3fe288b01288b013, 0h3fe179eabbd899a1, 0hbc800e7c6417e0b4},
	{0h3fe27350b8812735, 0h3fe19ee6b467c96f, 0hbc79d1a11443f10c},
	{0h3fe25e22708092f1, 0h3fe1c3b81f713c25, 0hbc80dac1c4c810e9},
	{0h3fe2492492492492, 0h3fe1e85f5e7040d0, 0h3c7ef62cd2f9f1e3},
	{0h3fe23456789abcdf, 0h3fe20cdcd192ab6e, 0hbc8b2bf0bc229014},
	{0h3fe21fb78121fb78, 0h3fe23130d7bebf43, 0hbc8f48725e374d6e},
	{0h3fe20b470c67c0d9, 0h3fe2555bce98f7cb, 0h3c7e021d6d6881e7},
	{0h3fe1f7047dc11f70, 0h3fe2795e1289b11b, 0hbc6487c0c246978e},
	{0h3fe1e2ef3b3fb874, 0h3fe29d37fec2b08b, 0hbc7bd1949a2d1982},
	{0h3fe1cf06ada2811d, 0h3fe2c0e9ed448e8c, 0hbc81a158f3917586},
	{0h3fe1bb4a4046ed29, 0h3fe2e47436e40268, 0h3c80150861a4886b},
	{0h3fe1a7b9611a7b96, 0h3fe307d7334f10be, 0h3c6fb590a1f566da},
	{0h3fe19453808ca29c, 0h3fe32b1339121d71, 0h3c7902ab5b3d916b},
	{0h3fe1811811811812, 0h3fe34e289d9ce1d3, 0h3c66eb92d885ce4f},
	{0h3fe16e0689427379, 0h3fe37117b54747b6, 0hbc7d117edbdd9103},
	{0h3fe15b1e5f75270d, 0h3fe393e0d3562a1a, 0hbc858eef67f2483a},
	{0h3fe1485f0e0acd3b, 0h3fe3b68449fffc23, 0hbc841c484f9e9b26},
	{0h3fe135c81135c811, 0h3fe3d9026a7156fb, 0hbc86fef670bd4b62},
	{0h3fe12358e75d3033, 0h3fe3fb5b84d16f42, 0h3c86d3a754172aef},
	{0h3fe1111111111111, 0h3fe41d8fe84672ae, 0h3c89192f30bd1806},
	{0h3fe0fef010fef011, 0h3fe43f9fe2f9ce67, 0h3c8e9c9ee6d83b86},
	{0h3fe0ecf56be69c90, 0h3fe4618bc21c5ec2, 0h3c8f42decdeccf1d},
	{0h3fe0db20a88f4696, 0h3fe48353d1ea88df, 0h3c8cf57a2ecc07f4},
	{0h3fe0c9714fbcda3b, 0h3fe4a4f85db03ebb, 0h3c313dfa3d3761b6},
	{0h3fe0b7e6ec259dc8, 0h3fe4c679afccee3a, 0hbc83a5c4c8b39e41},
	{0h3fe0a6810a6810a7, 0h3fe4e7d811b75bb1, 0hbc88d3d9ea6e9ea9},
	{0h3fe0953f39010954, 0h3fe50913cc01686b, 0h3c82f2ce96c2d5b1},
	{0h3fe0842108421084, 0h3fe52a2d265bc5ab, 0hbc61883750ea4d0a},
	{0h3fe073260a47f7c6, 0h3fe54b2467999498, 0hbc85baaf5d2f09f4},
	{0h3fe0624dd2f1a9fc, 0h3fe56bf9d5b3f399, 0h3c80471885cd8ff3},
	{0h3fe05197f7d73404, 0h3fe58cadb5cd7989, 0h3c7849792ec98458},
	{0h3fe0410410410410, 0h3fe5ad404c359f2d, 0hbc435955683f7196},
	{0h3fe03091b51f5e1a, 0h3fe5cdb1dc6c1765, 0hbc8cc2470e8a3df4},
	{0h3fe0204081020408, 0h3fe5ee02a9241675, 0h3c8c358257f49082},
	{0h3fe0101010101010, 0h3fe60e32f44788d9, 0hbc7ac1bb52fa589b},
}
