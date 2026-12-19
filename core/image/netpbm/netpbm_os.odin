package netpbm

import "base:runtime"
import "core:os"

load :: proc {
	load_from_file,
	load_from_bytes,
	load_from_context,
}

// If `vfs` is set, `filename` is resolved inside that directory or VFS root.
load_from_file :: proc(filename: string, options := Options{}, allocator := context.allocator, vfs: ^os.File = nil) -> (img: ^Image, err: Error) {
	context.allocator = allocator

	data, data_err := os.read_entire_file(filename, allocator, vfs = vfs); defer delete(data)
	if alloc_err, is_alloc_err := data_err.(runtime.Allocator_Error); is_alloc_err {
		return nil, alloc_err
	}
	if data_err == nil {
		return load_from_bytes(data, options, allocator)
	} else {
		err = .Unable_To_Read_File
		return
	}
}

save :: proc {
	save_to_file,
	save_to_buffer,
}

// If `vfs` is set, `filename` is resolved inside that directory or VFS root.
save_to_file :: proc(filename: string, img: ^Image, custom_info: Info = {}, allocator := context.allocator, vfs: ^os.File = nil) -> (err: Error) {
	context.allocator = allocator

	data: []byte; defer delete(data)
	data = save_to_buffer(img, custom_info) or_return

	if save_err := os.write_entire_file(filename, data, vfs = vfs); save_err != nil {
		if alloc_err, is_alloc_err := save_err.(runtime.Allocator_Error); is_alloc_err {
			return alloc_err
		}
		return .Unable_To_Write_File
	}

	return Format_Error.None
}
