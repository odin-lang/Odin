#+build !freestanding
#+build !js
package encoding_hxa

import "base:runtime"
import "core:os"

read_from_file :: proc(filename: string, print_error := false, allocator := context.allocator, loc := #caller_location) -> (file: File, err: Error) {
	data, data_err := os.read_entire_file(filename, allocator, loc)
	if data_err != nil {
		if alloc_err, ok := data_err.(runtime.Allocator_Error); ok {
			return {}, alloc_err
		}
		return {}, .Unable_To_Read_File
	}
	file, err = read(data, filename, print_error, allocator, loc)
	if err != nil {
		delete(data, allocator, loc)
		return
	}
	file.backing = data
	return
}

write_to_file :: proc(filepath: string, file: File, allocator := context.allocator) -> Error {
	n := measure(file) or_return
	buf := make([]byte, n, allocator) or_return
	defer delete(buf, allocator)

	write_internal(&Writer{data = buf}, file)
	if os.write_entire_file(filepath, buf) != nil {
		return .Failed_File_Write
	}
	return nil
}
