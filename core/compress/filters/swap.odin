package compress_filters

// Swaps the bytes of each 2-byte word in place, and returns how many bytes it swapped; an odd last
// byte is left as is
swap2 :: proc "contextless" (data: []u8) -> (processed: int) #no_bounds_check {
	processed = len(data) &~ 1
	for i := 0; i < processed; i += 2 {
		data[i], data[i + 1] = data[i + 1], data[i]
	}
	return
}

// Reverses the bytes of each 4-byte word in place, and returns how many bytes it swapped; the last
// `len(data) % 4` bytes are left as is
swap4 :: proc "contextless" (data: []u8) -> (processed: int) #no_bounds_check {
	processed = len(data) &~ 3
	for i := 0; i < processed; i += 4 {
		put_be32(data, i, get_le32(data, i))
	}
	return
}
