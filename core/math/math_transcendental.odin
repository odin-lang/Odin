#+private
package math

import "base:intrinsics"

/*
Clean-room implementations of transcendental math primitives for targets without
a system libm (WASM, Freestanding / UEFI / DOS), with optional hardware FMA
acceleration where supported by the target ISA.

Primitives and published algorithmic references:

- sin_f64, cos_f64, sincos_f64:
  - Cody & Waite, "Software Manual for the Elementary Functions" (Prentice-Hall,
    1980) -- three-part modular range reduction by pi/2 for |x| < 2^20.
  - Payne & Hanek, "Radian Reduction for Trigonometric Functions", ACM SIGNUM
    Newsletter 18(1), Jan 1983, pp. 19-24 -- exact large-argument reduction for
    |x| >= 2^20 and near-cancellation fallback.
  - Remez minimax degree-5 even/odd polynomials on [-pi/4, pi/4], evaluated via
    Estrin's scheme with compensated 1 - r^2/2.

- exp_f64 (and double-double core _exp_dd_f64):
  - Ping Tak Peter Tang, "Table-Driven Implementation of the Exponential
    Function in IEEE Floating-Point Arithmetic", ACM TOMS 15(2), Jun 1989,
    pp. 144-157 -- 64-entry 2^(j/64) hi/lo table with degree-6 polynomial on
    [-ln(2)/128, ln(2)/128].

- pow_f64 (and double-double log core _log_dd_f64):
  - Ping Tak Peter Tang, "Table-Driven Implementation of the Logarithm Function
    in IEEE Floating-Point Arithmetic", ACM TOMS 16(4), Dec 1990, pp. 378-400 --
    128-entry reciprocal + ln(1 + j/128) hi/lo table.
  - Knuth (1969) TwoSum and Dekker (1971) / hardware FMA TwoProd for
    double-double y * ln(x), fed into _exp_dd_f64.
  - ISO/IEC 9899 (C99/C11) Annex F special-value semantics.

All lookup tables and constants were generated from scratch at 500-digit
decimal precision, and all minimax polynomial coefficients via a standalone
Remez exchange generator at 100-digit decimal precision (100-500 digit decimal
precision overall).
*/

USE_PURE_TRANSCENDENTALS :: #config(
	ODIN_MATH_PURE,
	ODIN_NO_CRT || ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32 || ODIN_OS == .Freestanding,
)

@(require_results)
_pure_sin_f64 :: proc "contextless" (x: f64) -> f64 #no_bounds_check {
	ax := abs(x)
	if ax < PI_OVER_4 {
		if ax < TRIG_TINY_THRESHOLD {
			return x
		}
		return _sin_poly_f64(x, 0)
	}
	if is_nan(x) || is_inf(x, 0) {
		return nan_f64()
	}
	q, r, c := _trig_reduce_pi2_f64(ax)
	res := _sin_poly_f64(r, c) if (q & 1) == 0 else _cos_poly_f64(r, c)
	if (q & 2) != 0 {
		res = -res
	}
	if x < 0 {
		res = -res
	}
	return res
}

@(require_results)
_pure_cos_f64 :: proc "contextless" (x: f64) -> f64 #no_bounds_check {
	ax := abs(x)
	if ax < PI_OVER_4 {
		if ax < TRIG_TINY_THRESHOLD {
			return 1
		}
		return _cos_poly_f64(ax, 0)
	}
	if is_nan(x) || is_inf(x, 0) {
		return nan_f64()
	}
	q, r, c := _trig_reduce_pi2_f64(ax)
	q = (q + 1) & 3
	res := _sin_poly_f64(r, c) if (q & 1) == 0 else _cos_poly_f64(r, c)
	if (q & 2) != 0 {
		res = -res
	}
	return res
}

@(require_results)
_pure_sincos_f64 :: proc "contextless" (x: f64) -> (sin, cos: f64) #no_bounds_check {
	ax := abs(x)
	if ax < PI_OVER_4 {
		if ax < TRIG_TINY_THRESHOLD {
			return x, 1
		}
		return _sin_poly_f64(x, 0), _cos_poly_f64(ax, 0)
	}
	if is_nan(x) || is_inf(x, 0) {
		return nan_f64(), nan_f64()
	}
	q, r, c := _trig_reduce_pi2_f64(ax)
	sp := _sin_poly_f64(r, c)
	cp := _cos_poly_f64(r, c)
	sin = sp if (q & 1) == 0 else cp
	cos = cp if (q & 1) == 0 else -sp
	if (q & 2) != 0 {
		sin = -sin
		cos = -cos
	}
	if x < 0 {
		sin = -sin
	}
	return
}

@(require_results)
_pure_exp_f64 :: proc "contextless" (x: f64) -> f64 #no_bounds_check {
	return _exp_dd_f64(x, 0)
}

@(require_results)
_pure_pow_f64 :: proc "contextless" (x, y: f64) -> f64 #no_bounds_check {
	if y == 0 || x == 1 {
		return 1
	}
	if is_nan(x) || is_nan(y) {
		return nan_f64()
	}
	if y == 1 {
		return x
	}
	if is_inf(y, 0) {
		ax := abs(x)
		if ax == 1 {
			return 1
		}
		if (ax > 1) == (y > 0) {
			return inf_f64(1)
		}
		return 0
	}
	if x == 0 {
		odd := _is_odd_int_f64(y)
		if y < 0 {
			return copy_sign(inf_f64(1), x) if odd else inf_f64(1)
		}
		return x if odd else 0
	}
	if is_inf(x, 0) {
		if x > 0 {
			return inf_f64(1) if y > 0 else 0
		}
		odd := _is_odd_int_f64(y)
		if y > 0 {
			return inf_f64(-1) if odd else inf_f64(1)
		}
		return -0.0 if odd else 0.0
	}

	neg := false
	ax := x
	if x < 0 {
		kind := _int_kind_f64(y)
		if kind == 0 {
			return nan_f64()
		}
		neg = kind == 1
		ax = -x
	}

	if ax == 1 {
		return -1 if neg else 1
	}
	if abs(y) > POW_LARGE_EXP_THRESHOLD {
		if (ax > 1) == (y > 0) {
			return inf_f64(-1) if neg else inf_f64(1)
		}
		return -0.0 if neg else 0.0
	}

	if y == 2 {
		r := ax * ax
		return -r if neg else r
	}
	if y == -1 {
		r := 1.0 / ax
		return -r if neg else r
	}
	if y == 0.5 {
		r := intrinsics.sqrt(ax)
		return -r if neg else r
	}

	lhi, llo := _log_dd_f64(ax)
	phi, plo := _two_prod(lhi, y)
	plo += llo * y
	s := phi + plo
	slo := (phi - s) + plo
	r := _exp_dd_f64(s, slo)
	return -r if neg else r
}
