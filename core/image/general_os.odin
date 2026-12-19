package image

import "base:runtime"
import "core:os"

load :: proc{
	load_from_bytes,
	load_from_file,
	load_from_context,
}

// If `vfs` is set, `filename` is resolved inside that directory or VFS root.
load_from_file :: proc(filename: string, options := Options{}, allocator := context.allocator, vfs: ^os.File = nil) -> (img: ^Image, err: Error) {
	data, data_err := os.read_entire_file(filename, allocator, vfs = vfs)
	defer delete(data, allocator)
	if alloc_err, is_alloc_err := data_err.(runtime.Allocator_Error); is_alloc_err {
		return nil, alloc_err
	}
	if data_err == nil {
		return load_from_bytes(data, options, allocator)
	} else {
		return nil, .Unable_To_Read_File
	}
}

which :: proc{
	which_bytes,
	which_file,
}

// If `vfs` is set, `path` is resolved inside that directory or VFS root.
which_file :: proc(path: string, vfs: ^os.File = nil) -> Which_File_Type {
	f, err := os.open(path, vfs = vfs)
	if err != nil {
		return .Unknown
	}
	header: [128]byte
	os.read(f, header[:])
	file_type := which_bytes(header[:])
	os.close(f)
	return file_type
}
