// wyhash final 4.3, adapted from Wang Yi's public domain implementation
// https://github.com/wangyi-fudan/wyhash (The Unlicense)

gb_internal gb_inline u64 wyhash_mix(u64 a, u64 b) {
	u64 lo, hi;
	mul_overflow_u64(a, b, &lo, &hi);
	return lo ^ hi;
}

gb_internal gb_inline u64 wyhash_read4(u8 const *p) {
	u32 x;
	memcpy(&x, p, sizeof(x));
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
	x = __builtin_bswap32(x);
#endif
	return x;
}

gb_internal gb_inline u64 wyhash_read8(u8 const *p) {
	u64 x;
	memcpy(&x, p, sizeof(x));
#if defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
	x = __builtin_bswap64(x);
#endif
	return x;
}

gb_internal u64 wyhash(void const *data, isize len, u64 seed) {
	u64 const k0 = 0x2d358dccaa6c78a5ull;
	u64 const k1 = 0x8bb84b93962eacc9ull;
	u64 const k2 = 0x4b33a62ed433d4a3ull;
	u64 const k3 = 0x4d5a2da51de1aa47ull;

	u8 const *p = cast(u8 const *)data;
	seed ^= wyhash_mix(seed ^ k0, k1);
	u64 a = 0, b = 0;
	if (len <= 16) {
		if (len >= 4) {
			isize offset = (len >> 3) << 2;
			a = (wyhash_read4(p) << 32) | wyhash_read4(p + offset);
			b = (wyhash_read4(p + len - 4) << 32) | wyhash_read4(p + len - 4 - offset);
		} else if (len != 0) {
			a = (cast(u64)p[0] << 16) | (cast(u64)p[len >> 1] << 8) | p[len-1];
		}
	} else {
		isize n = len;
		if (n >= 48) {
			u64 seed1 = seed, seed2 = seed;
			do {
				seed  = wyhash_mix(wyhash_read8(p)      ^ k1, wyhash_read8(p + 8)  ^ seed);
				seed1 = wyhash_mix(wyhash_read8(p + 16) ^ k2, wyhash_read8(p + 24) ^ seed1);
				seed2 = wyhash_mix(wyhash_read8(p + 32) ^ k3, wyhash_read8(p + 40) ^ seed2);
				p += 48;
				n -= 48;
			} while (n >= 48);
			seed ^= seed1 ^ seed2;
		}
		while (n > 16) {
			seed = wyhash_mix(wyhash_read8(p) ^ k1, wyhash_read8(p + 8) ^ seed);
			p += 16;
			n -= 16;
		}
		a = wyhash_read8(p + n - 16);
		b = wyhash_read8(p + n - 8);
	}

	u64 lo, hi;
	mul_overflow_u64(a ^ k1, b ^ seed, &lo, &hi);
	return wyhash_mix(lo ^ k0 ^ cast(u64)len, hi ^ k1);
}
