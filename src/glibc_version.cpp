// glibc's version numbers, read the same way by the compiler (glibc.cpp) and by the generator of its tables
// (gen/glibc_abi.cpp)

// "2.2.5" -> 20205: from two to `max_parts` numbers, each below 100; 0 for anything else
gb_internal u32 glibc_parse_version(String s, isize max_parts) {
	u32 parts[3] = {};
	isize count = 1;
	isize digits = 0;
	for (isize i = 0; i < s.len; i++) {
		if (s[i] == '.' && digits != 0 && count < max_parts) {
			count += 1;
			digits = 0;
		} else if (gb_char_is_digit(s[i]) && parts[count-1] < 10) {
			parts[count-1] = parts[count-1]*10 + (s[i] - '0');
			digits += 1;
		} else {
			return 0;
		}
	}
	if (count < 2 || digits == 0) {
		return 0;
	}
	return parts[0]*10000 + parts[1]*100 + parts[2];
}

// "GLIBC_2.2.5" -> 20205; 0 for anything else, such as "GLIBC_PRIVATE"
gb_internal u32 glibc_parse_node(String node) {
	String const prefix = str_lit("GLIBC_");
	return string_starts_with(node, prefix) ? glibc_parse_version(substring(node, prefix.len, node.len), 3) : 0;
}
