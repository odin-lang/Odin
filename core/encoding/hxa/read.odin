package encoding_hxa

import "base:intrinsics"
import "base:runtime"
import "core:fmt"

Read_Error :: enum {
	None,
	Short_Read,
	Invalid_Data,
	Unable_To_Read_File,
	Max_Depth_Exceeded,
}

// Reads the HxA file in `data`.
//
// Arrays, names and text in the result point into `data`, which must outlive the `File`, and may
// be unaligned: platforms without unaligned loads aren't supported. `file_destroy` frees `data`
// only if `file.backing` is set, as `read_from_file` does.
read :: proc(data: []byte, filename := "<input>", print_error := false, allocator := context.allocator, loc := #caller_location) -> (file: File, err: Error) {
	Reader :: struct {
		filename:    string,
		data:        []byte,
		offset:      int,
		print_error: bool,
		loc:         runtime.Source_Code_Location,
	}

	fail :: proc(r: ^Reader, err: Read_Error, format: string, args: ..any) -> Read_Error {
		if r.print_error {
			fmt.eprintf("HxA Error: file '%s' ", r.filename)
			fmt.eprintfln(format, ..args)
		}
		return err
	}

	remaining :: proc(r: ^Reader) -> int {
		return len(r.data) - r.offset
	}

	read_value :: proc(r: ^Reader, $T: typeid) -> (value: T, err: Read_Error) {
		if remaining(r) < size_of(T) {
			err = fail(r, .Short_Read, "failed to read value at offset %v", r.offset)
			return
		}
		value = intrinsics.unaligned_load((^T)(raw_data(r.data[r.offset:])))
		r.offset += size_of(T)
		return
	}

	read_type :: proc(r: ^Reader, $T: typeid, what: string) -> (value: T, err: Read_Error) {
		value = read_value(r, T) or_return
		if value > max(T) {
			err = fail(r, .Invalid_Data, "has %s type %d. Maximum value is %d", what, u8(value), u8(max(T)))
		}
		return
	}

	read_array :: proc(r: ^Reader, $T: typeid, count: u64) -> (value: []T, err: Read_Error) {
		if count > u64(remaining(r) / size_of(T)) {
			err = fail(r, .Short_Read, "failed to read array of %d elements at offset %v", count, r.offset)
			return
		}
		value = ([^]T)(raw_data(r.data[r.offset:]))[:int(count)]
		r.offset += size_of(T) * int(count)
		return
	}

	read_name :: proc(r: ^Reader) -> (name: string, err: Read_Error) {
		length := read_value(r, u8) or_return
		return string(read_array(r, byte, u64(length)) or_return), nil
	}

	make_entries :: proc(r: ^Reader, $T: typeid/[]$E, count: u32le, min_size: int) -> (entries: T, err: Error) {
		if u64(count) > u64(remaining(r) / min_size) {
			err = fail(r, .Short_Read, "has %v entries at offset %v, more than the rest of the file holds", count, r.offset)
			return
		}
		alloc_err: runtime.Allocator_Error
		entries, alloc_err = make(T, int(count), loc = r.loc)
		return entries, alloc_err
	}

	read_meta :: proc(r: ^Reader, meta_data: ^[]Meta, count: u32le, depth: int) -> Error {
		if depth > MAX_DEPTH {
			return fail(r, .Max_Depth_Exceeded, "nests meta data deeper than %v at offset %v", MAX_DEPTH, r.offset)
		}
		meta_data^ = make_entries(r, []Meta, count, size_of(u8) + size_of(Meta_Value_Type) + size_of(u32le)) or_return
		for &m in meta_data^ {
			m.name = read_name(r) or_return
			type := read_type(r, Meta_Value_Type, "meta value") or_return
			length := read_value(r, u32le) or_return

			switch type {
			case .Int64:  m.value = read_array(r, i64le, u64(length))             or_return
			case .Double: m.value = read_array(r, f64le, u64(length))             or_return
			case .Node:   m.value = read_array(r, Node_Index, u64(length))        or_return
			case .Text:   m.value = string(read_array(r, byte, u64(length)) or_return)
			case .Binary: m.value = read_array(r, byte, u64(length))              or_return
			case .Meta:
				m.value = []Meta{}
				read_meta(r, &m.value.([]Meta), length, depth + 1) or_return
			}
		}
		return nil
	}

	read_layer_stack :: proc(r: ^Reader, layers: ^Layer_Stack, capacity: u64) -> Error {
		count := read_value(r, u32le) or_return
		layers^ = make_entries(r, Layer_Stack, count, size_of(u8) + size_of(u8) + size_of(Layer_Data_Type)) or_return
		for &layer in layers^ {
			layer.name = read_name(r) or_return
			layer.components = read_value(r, u8) or_return
			type := read_type(r, Layer_Data_Type, "layer data") or_return
			data_len, overflow := intrinsics.overflow_mul(u64(layer.components), capacity)
			if overflow {
				data_len = max(u64)
			}

			switch type {
			case .Uint8:  layer.data = read_array(r, u8,    data_len) or_return
			case .Int32:  layer.data = read_array(r, i32le, data_len) or_return
			case .Float:  layer.data = read_array(r, f32le, data_len) or_return
			case .Double: layer.data = read_array(r, f64le, data_len) or_return
			}
		}
		return nil
	}

	read_nodes :: proc(r: ^Reader, file: ^File) -> Error {
		file.header = read_value(r, Header) or_return
		if file.magic_number != MAGIC_NUMBER {
			return fail(r, .Invalid_Data, "has invalid magic number 0x%x", file.magic_number)
		}
		if file.version > LATEST_VERSION {
			return fail(r, .Invalid_Data, "has version %v. Latest supported is %v", file.version, LATEST_VERSION)
		}

		file.nodes = make_entries(r, []Node, file.internal_node_count, size_of(Node_Type) + size_of(u32le)) or_return
		for &node in file.nodes {
			type := read_type(r, Node_Type, "node") or_return
			read_meta(r, &node.meta_data, read_value(r, u32le) or_return, 1) or_return

			switch type {
			case .Meta_Only:
				// Okay
			case .Geometry:
				node.content = Node_Geometry{}
				g := &node.content.(Node_Geometry)

				g.vertex_count = read_value(r, u32le) or_return
				read_layer_stack(r, &g.vertex_stack, u64(g.vertex_count)) or_return
				g.edge_corner_count = read_value(r, u32le) or_return
				read_layer_stack(r, &g.corner_stack, u64(g.edge_corner_count)) or_return
				if file.version > 2 {
					read_layer_stack(r, &g.edge_stack, u64(g.edge_corner_count)) or_return
				}
				g.face_count = read_value(r, u32le) or_return
				read_layer_stack(r, &g.face_stack, u64(g.face_count)) or_return

			case .Image:
				node.content = Node_Image{resolution = {1, 1, 1}}
				img := &node.content.(Node_Image)

				img.type = read_type(r, Image_Type, "image") or_return
				for d in 0..<image_dimensions(img.type) {
					img.resolution[d] = read_value(r, u32le) or_return
				}
				pixels, ok := image_pixel_count(img^)
				if !ok {
					return fail(r, .Invalid_Data, "has an image of more than %v pixels", max(u64))
				}
				read_layer_stack(r, &img.image_stack, pixels) or_return
			}
		}
		return nil
	}

	context.allocator = allocator
	r := Reader{
		filename    = filename,
		data        = data,
		print_error = print_error,
		loc         = loc,
	}
	file.allocator = allocator
	err = read_nodes(&r, &file)
	if err != nil {
		nodes_destroy(file.nodes, loc = loc)
		file.nodes = nil
	}
	return
}
