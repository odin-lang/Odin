package jpeg

import "base:runtime"
import "core:os"

load :: proc{load_from_file, load_from_bytes, load_from_context}

// If `vfs` is set, `filename` is resolved inside that directory or VFS root.
load_from_file :: proc(filename: string, options := Options{}, allocator := context.allocator, vfs: ^os.File = nil) -> (img: ^Image, err: Error) {
	context.allocator = allocator

	data, data_err := os.read_entire_file(filename, allocator, vfs = vfs)
	defer delete(data, allocator)

	if alloc_err, is_alloc_err := data_err.(runtime.Allocator_Error); is_alloc_err {
		return nil, alloc_err
	}
	if data_err == nil {
		return load_from_bytes(data, options)
	} else {
		return nil, .Unable_To_Read_File
	}
}

save :: proc{save_to_buffer, save_to_file}

// If `vfs` is set, `output` is resolved inside that directory or VFS root.
save_to_file :: proc(output: string, img: ^Image, options := Options{}, quality := DEFAULT_QUALITY, subsampling := DEFAULT_SUBSAMPLING, profile := DEFAULT_PROFILE, save_options := Save_Options{}, allocator := context.allocator, vfs: ^os.File = nil) -> (err: Error) {
	context.allocator = allocator

	out: [dynamic]byte
	defer delete(out)

	save_to_buffer(&out, img, options, quality, subsampling, profile, save_options) or_return
	write_err := os.write_entire_file(output, out[:], vfs = vfs)

	if alloc_err, is_alloc_err := write_err.(runtime.Allocator_Error); is_alloc_err {
		return alloc_err
	}
	return nil if write_err == nil else .Unable_To_Write_File
}
