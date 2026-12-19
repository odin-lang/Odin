package encoding_hxa

import "base:intrinsics"

Write_Error :: enum {
	None,
	Buffer_Too_Small,
	Failed_File_Write,
	Invalid_Data,
}

// Writes `file` to `buf` and returns the number of bytes written, or `.Buffer_Too_Small` if
// `buf` is shorter than `required_write_size(file)`.
//
// Returns `.Invalid_Data` for what HxA can't hold, or `read` won't read back: a name over 255
// bytes, more than `max(u32)` entries in an array, layer data that isn't `components` values per
// element of its stack, an `Image_Type` out of range, an image of more than `max(u64)` pixels, or
// meta nested deeper than `MAX_DEPTH`.
write :: proc(buf: []byte, file: File) -> (n: int, err: Write_Error) {
	n = measure(file) or_return
	if len(buf) < n {
		return 0, .Buffer_Too_Small
	}
	write_internal(&Writer{data = buf}, file)
	return
}

required_write_size :: proc(file: File) -> (n: int) {
	n, _ = measure(file)
	return
}


@(private)
Writer :: struct {
	data:       []byte,
	offset:     int,
	dummy_pass: bool,
	err:        Write_Error,
}

@(private)
measure :: proc(file: File) -> (n: int, err: Write_Error) {
	w := Writer{dummy_pass = true}
	write_internal(&w, file)
	return w.offset, w.err
}

@(private)
write_internal :: proc(w: ^Writer, file: File) {
	write_raw :: proc(w: ^Writer, data: rawptr, count, size: int) {
		n, overflow := intrinsics.overflow_mul(count, size)
		if overflow || n > max(int) - w.offset {
			w.offset = max(int)
			return
		}
		if !w.dummy_pass {
			copy(w.data[w.offset:], ([^]byte)(data)[:n])
		}
		w.offset += n
	}
	write_value :: proc(w: ^Writer, value: $T) {
		value := value
		write_raw(w, &value, 1, size_of(T))
	}
	write_length :: proc(w: ^Writer, length: int) {
		if u64(length) > u64(max(u32)) {
			w.err = .Invalid_Data
		}
		write_value(w, u32le(length))
	}
	write_name :: proc(w: ^Writer, name: string) {
		if len(name) > int(max(u8)) {
			w.err = .Invalid_Data
		}
		write_value(w, u8(len(name)))
		write_raw(w, raw_data(name), len(name), 1)
	}

	write_metadata :: proc(w: ^Writer, meta_data: []Meta, depth: int) {
		if depth > MAX_DEPTH {
			w.err = .Invalid_Data
		}
		write_length(w, len(meta_data))
		for m in meta_data {
			write_name(w, m.name)

			type:   Meta_Value_Type
			data:   rawptr
			count:  int
			size:   int
			nested: []Meta
			switch v in m.value {
			case []i64le:      type, data, count, size = .Int64,  raw_data(v), len(v), size_of(i64le)
			case []f64le:      type, data, count, size = .Double, raw_data(v), len(v), size_of(f64le)
			case []Node_Index: type, data, count, size = .Node,   raw_data(v), len(v), size_of(Node_Index)
			case string:       type, data, count, size = .Text,   raw_data(v), len(v), 1
			case []byte:       type, data, count, size = .Binary, raw_data(v), len(v), 1
			case []Meta:       type, nested = .Meta, v
			}
			write_value(w, type)
			if type == .Meta {
				write_metadata(w, nested, depth + 1)
			} else {
				write_length(w, count)
				write_raw(w, data, count, size)
			}
		}
	}

	write_layer_stack :: proc(w: ^Writer, layers: Layer_Stack, capacity: u64) {
		write_length(w, len(layers))
		for layer in layers {
			write_name(w, layer.name)
			write_value(w, layer.components)

			type:  Layer_Data_Type
			data:  rawptr
			count: int
			size:  int
			switch v in layer.data {
			case []u8:    type, data, count, size = .Uint8,  raw_data(v), len(v), size_of(u8)
			case []i32le: type, data, count, size = .Int32,  raw_data(v), len(v), size_of(i32le)
			case []f32le: type, data, count, size = .Float,  raw_data(v), len(v), size_of(f32le)
			case []f64le: type, data, count, size = .Double, raw_data(v), len(v), size_of(f64le)
			}
			expected, overflow := intrinsics.overflow_mul(u64(layer.components), capacity)
			if overflow || u64(count) != expected {
				w.err = .Invalid_Data
			}
			write_value(w, type)
			write_raw(w, data, count, size)
		}
	}

	write_value(w, u32le(MAGIC_NUMBER))
	write_value(w, u32le(LATEST_VERSION))
	write_length(w, len(file.nodes))

	for node in file.nodes {
		node_type: Node_Type
		switch content in node.content {
		case Node_Geometry: node_type = .Geometry
		case Node_Image:    node_type = .Image
		}
		write_value(w, node_type)
		write_metadata(w, node.meta_data, 1)

		switch content in node.content {
		case Node_Geometry:
			write_value(w, content.vertex_count)
			write_layer_stack(w, content.vertex_stack, u64(content.vertex_count))
			write_value(w, content.edge_corner_count)
			write_layer_stack(w, content.corner_stack, u64(content.edge_corner_count))
			write_layer_stack(w, content.edge_stack, u64(content.edge_corner_count))
			write_value(w, content.face_count)
			write_layer_stack(w, content.face_stack, u64(content.face_count))
		case Node_Image:
			if content.type > max(Image_Type) {
				w.err = .Invalid_Data
			}
			write_value(w, content.type)
			for d in 0..<image_dimensions(content.type) {
				write_value(w, content.resolution[d])
			}
			pixels, ok := image_pixel_count(content)
			if !ok {
				w.err = .Invalid_Data
			}
			write_layer_stack(w, content.image_stack, pixels)
		}
	}
}
