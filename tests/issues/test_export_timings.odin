package test_export_timings

import "core:encoding/json"
import "core:os"

main :: proc() {
	data, err := os.read_entire_file("timings.json", context.allocator)
	assert(err == nil)
	defer delete(data)

	assert(json.is_valid(data, .JSON))
}
