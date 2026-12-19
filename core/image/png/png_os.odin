package png

import "base:runtime"
import "core:os"

/*
Loads a PNG image from a file path, byte slice, or `compress.Context`
*/
load :: proc{load_from_file, load_from_bytes, load_from_context}

/*
Loads a PNG image from a file

*Allocates Using Provided Allocator*

Inputs:
- filename: Path to the PNG file; resolved inside `vfs` when `vfs` is non-nil
- options: Load and post-processing options (default: {})
- allocator: For the returned `Image`, its pixels, metadata, and temporary file buffer
  (default: context.allocator)
- vfs: Optional directory or VFS root file handle (default: nil)

Returns:
- img: The loaded image, freed with `destroy`, or `nil` on error
- err: `.Unable_To_Read_File`, an allocation error, any error from `load_from_bytes`, or `nil`
*/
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

/*
Encodes an `Image` as PNG to a dynamic byte array or file
*/
save :: proc{save_to_buffer, save_to_file}

/*
Encodes an `Image` as PNG and writes it to a file

*Allocates Using Provided Allocator*

Inputs:
- output: Destination file path; resolved inside `vfs` when `vfs` is non-nil
- img: The image to encode
- options: Reserved for future save options (default: {})
- level: Deflate compression level (default: DEFAULT_LEVEL)
- filter: Per-row scanline filter strategy (default: .Adaptive)
- save_options: Strategy, interlacing, target bit depth, and extra chunks; see `Save_Options`
  (default: {})
- allocator: For the temporary encoded buffer and compressor state (default: context.allocator)
- vfs: Optional directory or VFS root file handle (default: nil)

Returns:
- err: `.Unable_To_Write_File`, an allocation error, any error from `save_to_buffer`, or `nil`
*/
save_to_file :: proc(output: string, img: ^Image, options := Options{}, level := DEFAULT_LEVEL, filter := Filter_Strategy.Adaptive, save_options := Save_Options{}, allocator := context.allocator, vfs: ^os.File = nil) -> (err: Error) {
	context.allocator = allocator

	out: [dynamic]byte
	defer delete(out)

	save_to_buffer(&out, img, options, level, filter, save_options) or_return
	write_err := os.write_entire_file(output, out[:], vfs = vfs)

	if alloc_err, is_alloc_err := write_err.(runtime.Allocator_Error); is_alloc_err {
		return alloc_err
	}
	return nil if write_err == nil else .Unable_To_Write_File
}
