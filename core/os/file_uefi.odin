#+private
package os

import "base:runtime"

import "core:io"
import "core:strings"
import "core:sys/uefi"
import "core:time"

File_Impl :: struct {
	file:      File,
	name:      string,
	fullpath:  string,
	console:   Maybe(runtime.UEFI_Console_Stream),
	stdin:     bool,
	handle:    ^uefi.EFI_FILE_PROTOCOL,
	flags:     File_Flags,
	writable:  bool,
	is_dir:    bool,
	allocator: runtime.Allocator,
}

@(init)
init_std_files :: proc "contextless" () {
	new_std :: proc "contextless" (impl: ^File_Impl, name: string, console: Maybe(runtime.UEFI_Console_Stream)) -> ^File {
		impl.file.impl   = impl
		impl.name        = name
		impl.fullpath    = name
		impl.console     = console
		impl.stdin       = console == nil
		impl.file.stream = {data = impl, procedure = _file_stream_proc}
		return &impl.file
	}

	@(static) files: [3]File_Impl
	stdin  = new_std(&files[0], "stdin",  nil)
	stdout = new_std(&files[1], "stdout", .Stdout)
	stderr = new_std(&files[2], "stderr", .Stderr)
}

@(private="package")
_Uefi_Volume :: struct {
	name:   string,
	handle: uefi.EFI_HANDLE,
	root:   ^uefi.EFI_FILE_PROTOCOL,
}

@(private="package")
_uefi_fs: struct {
	ready:   bool,
	shell:   ^uefi.EFI_SHELL_PROTOCOL,
	volumes: []_Uefi_Volume,
	boot:    int,
	cwd:     string,
}

@(private="package")
_uefi_wlen :: proc "contextless" (w: [^]u16) -> int {
	n := 0
	if w != nil {
		for w[n] != 0 {
			n += 1
		}
	}
	return n
}

@(private="package")
_uefi_wstring :: proc "contextless" (w: cstring16) -> []u16 {
	p := cast([^]u16)w
	return p[:_uefi_wlen(p)]
}

@(private="package")
_uefi_utf16 :: proc(s: string, allocator: runtime.Allocator) -> (w: cstring16, err: runtime.Allocator_Error) {
	buf := make([]u16, len(s) + 1, allocator) or_return
	uefi.utf8_to_ucs2(buf, s)
	return cstring16(raw_data(buf)), nil
}

@(private="package")
_uefi_utf8 :: proc(w: []u16, allocator: runtime.Allocator) -> (s: string, err: runtime.Allocator_Error) {
	n := 0
	for c in w {
		if c == 0 {
			break
		}
		n += 1 if c < 0x80 else 2 if c < 0x800 else 3
	}
	buf := make([]u8, n, allocator) or_return
	s, _ = uefi.ucs2_to_utf8(buf, w)
	return
}

@(private="package")
_uefi_loaded_image :: proc() -> ^uefi.EFI_LOADED_IMAGE_PROTOCOL {
	guid := uefi.EFI_LOADED_IMAGE_PROTOCOL_GUID
	p: rawptr
	if uefi.is_error(uefi.boot_services.HandleProtocol(uefi.image_handle, &guid, &p)) {
		return nil
	}
	return (^uefi.EFI_LOADED_IMAGE_PROTOCOL)(p)
}

@(private="package")
_uefi_shell :: proc() -> ^uefi.EFI_SHELL_PROTOCOL {
	_uefi_fs_init()
	return _uefi_fs.shell
}

@(private="package")
_uefi_fs_init :: proc() {
	if _uefi_fs.ready {
		return
	}
	_uefi_fs.ready = true
	_uefi_fs.boot  = -1
	bs := uefi.boot_services

	shell_guid := uefi.EFI_SHELL_PROTOCOL_GUID
	shell: rawptr
	if !uefi.is_error(bs.LocateProtocol(&shell_guid, nil, &shell)) {
		_uefi_fs.shell = (^uefi.EFI_SHELL_PROTOCOL)(shell)
	}

	image := _uefi_loaded_image()

	fs_guid := uefi.EFI_SIMPLE_FILE_SYSTEM_PROTOCOL_GUID
	count: uint
	handles: [^]uefi.EFI_HANDLE
	if uefi.is_error(bs.LocateHandleBuffer(.ByProtocol, &fs_guid, nil, &count, &handles)) {
		count = 0
	}
	defer if handles != nil {
		bs.FreePool(handles)
	}

	volumes, alloc_err := make([]_Uefi_Volume, count, file_allocator())
	if alloc_err != nil {
		return
	}
	_uefi_fs.volumes = volumes
	for &v, i in volumes {
		v.handle = handles[i]
		if image != nil && image.DeviceHandle == v.handle {
			_uefi_fs.boot = i
		}
		v.name = _uefi_volume_mapping(v.handle)
		if v.name == "" {
			v.name = _uefi_volume_default_name(i)
		}
	}
	_uefi_fs.cwd = _uefi_initial_cwd(image)
}

@(private="file")
_uefi_volume_default_name :: proc(i: int) -> string {
	buf: [24]u8
	n := len(buf) - 1
	buf[n] = ':'
	for v := i; ; v /= 10 {
		n -= 1
		buf[n] = '0' + u8(v % 10)
		if v < 10 {
			break
		}
	}
	n -= 2
	buf[n], buf[n+1] = 'F', 'S'
	s, _ := clone_string(string(buf[n:]), file_allocator())
	return s
}

@(private="file")
_uefi_volume_mapping :: proc(handle: uefi.EFI_HANDLE) -> string {
	shell := _uefi_fs.shell
	if shell == nil {
		return ""
	}
	guid := uefi.EFI_DEVICE_PATH_PROTOCOL_GUID
	dp: rawptr
	if uefi.is_error(uefi.boot_services.HandleProtocol(handle, &guid, &dp)) {
		return ""
	}
	path := (^uefi.EFI_DEVICE_PATH_PROTOCOL)(dp)
	mapping := shell.GetMapFromDevicePath(&path)
	if mapping == nil {
		return ""
	}
	if path.Type != uefi.END_OF_HARDWARE_DEVICE_PATH_TYPE || path.SubType != uefi.END_ENTIRE_DEVICE_PATH_SUBTYPE {
		return ""
	}

	w := _uefi_wstring(mapping)
	chosen: []u16
	for start := 0; start < len(w); {
		end := start
		for end < len(w) && w[end] != ';' {
			end += 1
		}
		entry := w[start:end]
		start = end + 1
		if len(entry) > 2 && (entry[0] | 0x20) == 'f' && (entry[1] | 0x20) == 's' {
			chosen = entry
			break
		}
	}
	if chosen == nil {
		return ""
	}

	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	name, err := _uefi_utf8(chosen, temp_allocator)
	if err != nil {
		return ""
	}
	if name[len(name)-1] != ':' {
		name, err = concatenate({name, ":"}, temp_allocator)
		if err != nil {
			return ""
		}
	}
	upper, upper_err := strings.to_upper(name, file_allocator())
	if upper_err != nil {
		return ""
	}
	return upper
}

@(private="package")
_uefi_image_file_path :: proc(image: ^uefi.EFI_LOADED_IMAGE_PROTOCOL, allocator: runtime.Allocator) -> (path: string, err: Error) {
	if image == nil || image.FilePath == nil {
		return "", .Not_Exist
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
	units := make([dynamic]u16, temp_allocator)
	node := image.FilePath
	for node.Type != uefi.END_OF_HARDWARE_DEVICE_PATH_TYPE || node.SubType != uefi.END_ENTIRE_DEVICE_PATH_SUBTYPE {
		length := int(node.Length[0]) | int(node.Length[1]) << 8
		if length < size_of(uefi.EFI_DEVICE_PATH_PROTOCOL) {
			break
		}
		if node.Type == uefi.MEDIA_DEVICE_PATH_TYPE && node.SubType == uefi.FILE_PATH_DEVICE_PATH_SUBTYPE {
			name := ([^]u16)(uintptr(node) + size_of(uefi.EFI_DEVICE_PATH_PROTOCOL))[:(length - size_of(uefi.EFI_DEVICE_PATH_PROTOCOL)) / 2]
			for len(name) > 0 && name[len(name)-1] == 0 {
				name = name[:len(name)-1]
			}
			if len(units) > 0 && units[len(units)-1] != '\\' && (len(name) == 0 || name[0] != '\\') {
				append(&units, '\\') or_return
			}
			append(&units, ..name) or_return
		}
		node = (^uefi.EFI_DEVICE_PATH_PROTOCOL)(uintptr(node) + uintptr(length))
	}
	if len(units) == 0 {
		return "", .Not_Exist
	}
	path = _uefi_utf8(units[:], allocator) or_return
	return
}

@(private="file")
_uefi_initial_cwd :: proc(image: ^uefi.EFI_LOADED_IMAGE_PROTOCOL) -> string {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	if shell := _uefi_fs.shell; shell != nil {
		if cur := shell.GetCurDir(nil); cur != nil {
			if s, err := _uefi_utf8(_uefi_wstring(cur), temp_allocator); err == nil {
				if cleaned, clean_err := clean_path(s, file_allocator()); clean_err == nil {
					return cleaned
				}
			}
		}
	}
	volume: string
	directory := "\\"
	switch {
	case _uefi_fs.boot >= 0:
		volume = _uefi_fs.volumes[_uefi_fs.boot].name
		if file, err := _uefi_image_file_path(image, temp_allocator); err == nil {
			if d, _ := split_path(file); d != "" {
				directory = d
			}
		}
	case len(_uefi_fs.volumes) > 0:
		volume = _uefi_fs.volumes[0].name
	case:
		return ""
	}
	joined, err := concatenate({volume, "\\", directory}, temp_allocator)
	if err != nil {
		return ""
	}
	cleaned, clean_err := clean_path(joined, file_allocator())
	if clean_err != nil {
		return ""
	}
	return cleaned
}

@(private="file")
_uefi_find_volume :: proc(name: string) -> ^_Uefi_Volume {
	_uefi_fs_init()
	for &v in _uefi_fs.volumes {
		if strings.equal_fold(v.name, name) {
			return &v
		}
	}
	shell := _uefi_fs.shell
	if shell == nil {
		return nil
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	w, err := _uefi_utf16(name, temp_allocator)
	if err != nil {
		return nil
	}
	dp := shell.GetDevicePathFromMap(w)
	if dp == nil {
		return nil
	}
	guid := uefi.EFI_SIMPLE_FILE_SYSTEM_PROTOCOL_GUID
	handle: uefi.EFI_HANDLE
	if uefi.is_error(uefi.boot_services.LocateDevicePath(&guid, &dp, &handle)) {
		return nil
	}
	for &v in _uefi_fs.volumes {
		if v.handle == handle {
			return &v
		}
	}
	return nil
}

@(private="file")
_uefi_volume_root :: proc(v: ^_Uefi_Volume) -> (root: ^uefi.EFI_FILE_PROTOCOL, err: Error) {
	if v.root != nil {
		return v.root, nil
	}
	guid := uefi.EFI_SIMPLE_FILE_SYSTEM_PROTOCOL_GUID
	p: rawptr
	if status := uefi.boot_services.HandleProtocol(v.handle, &guid, &p); uefi.is_error(status) {
		return nil, _get_platform_error(status)
	}
	sfs := (^uefi.EFI_SIMPLE_FILE_SYSTEM_PROTOCOL)(p)
	if status := sfs.OpenVolume(sfs, &root); uefi.is_error(status) {
		return nil, _get_platform_error(status)
	}
	v.root = root
	return
}

@(private="file")
_uefi_resolve :: proc(path: string, allocator: runtime.Allocator) -> (root: ^uefi.EFI_FILE_PROTOCOL, inner: cstring16, absolute: string, err: Error) {
	if path == "" {
		err = .Not_Exist
		return
	}
	absolute = _get_absolute_path(path, allocator) or_return
	n := _volume_name_len(absolute)
	v := _uefi_find_volume(absolute[:n])
	if v == nil {
		err = .Not_Exist
		return
	}
	root = _uefi_volume_root(v) or_return
	rest := absolute[n:]
	if rest == "" || rest == "\\" {
		rest = "."
	}
	inner = _uefi_utf16(rest, allocator) or_return
	return
}

@(private="package")
_uefi_open_path :: proc(path: string, mode, attributes: u64) -> (h: ^uefi.EFI_FILE_PROTOCOL, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	root, inner, _ := _uefi_resolve(path, temp_allocator) or_return
	if status := root.Open(root, &h, inner, mode, attributes); uefi.is_error(status) {
		return nil, _get_platform_error(status)
	}
	return
}

@(private="package")
_uefi_get_info :: proc(h: ^uefi.EFI_FILE_PROTOCOL, allocator: runtime.Allocator) -> (info: ^uefi.EFI_FILE_INFO, err: Error) {
	guid := uefi.EFI_FILE_INFO_ID
	size := uint(size_of(uefi.EFI_FILE_INFO) + 256)
	for {
		buf := runtime.mem_alloc(int(size), align_of(uefi.EFI_FILE_INFO), allocator) or_return
		status := h.GetInfo(h, &guid, &size, raw_data(buf))
		if !uefi.is_error(status) {
			return (^uefi.EFI_FILE_INFO)(raw_data(buf)), nil
		}
		runtime.mem_free(raw_data(buf), allocator)
		if status != uefi.EFI_BUFFER_TOO_SMALL {
			return nil, _get_platform_error(status)
		}
	}
}

@(private="file")
_uefi_set_info :: proc(h: ^uefi.EFI_FILE_PROTOCOL, info: ^uefi.EFI_FILE_INFO) -> Error {
	guid := uefi.EFI_FILE_INFO_ID
	return _get_platform_error(h.SetInfo(h, &guid, uint(info.Size), info))
}

@(private="package")
_uefi_info_name :: proc(info: ^uefi.EFI_FILE_INFO) -> []u16 {
	p := ([^]u16)(&info.FileName)
	return p[:_uefi_wlen(p)]
}

@(private="file")
_uefi_time_from_efi :: proc(t: uefi.EFI_TIME) -> time.Time {
	if t.Year == 0 {
		return {}
	}
	r, ok := time.components_to_time(t.Year, t.Month, t.Day, t.Hour, t.Minute, t.Second, t.Nanosecond)
	if !ok {
		return {}
	}
	if t.TimeZone != uefi.EFI_UNSPECIFIED_TIMEZONE {
		r = time.time_add(r, time.Duration(t.TimeZone) * time.Minute)
	}
	return r
}

@(private="file")
_uefi_time_to_efi :: proc(t: time.Time) -> (e: uefi.EFI_TIME) {
	year, month, day := time.date(t)
	hour, minute, second := time.clock(t)
	e.Year       = u16(year)
	e.Month      = u8(month)
	e.Day        = u8(day)
	e.Hour       = u8(hour)
	e.Minute     = u8(minute)
	e.Second     = u8(second)
	e.Nanosecond = u32(time.to_unix_nanoseconds(t) %% 1e9)
	e.TimeZone   = uefi.EFI_UNSPECIFIED_TIMEZONE
	return
}

@(private="package")
_uefi_file_info :: proc(info: ^uefi.EFI_FILE_INFO, fullpath: string) -> (fi: File_Info) {
	fi.fullpath = fullpath
	_, fi.name = split_path(fullpath)
	fi.size = i64(info.FileSize)
	if info.Attribute & uefi.EFI_FILE_DIRECTORY != 0 {
		fi.type = .Directory
		fi.mode = Permissions_Default_Directory
	} else {
		fi.type = .Regular
		fi.mode = Permissions_Default_File
	}
	if info.Attribute & uefi.EFI_FILE_READ_ONLY != 0 {
		fi.mode -= Permissions_Write_All
	}
	fi.creation_time     = _uefi_time_from_efi(info.CreateTime)
	fi.modification_time = _uefi_time_from_efi(info.ModificationTime)
	fi.access_time       = _uefi_time_from_efi(info.LastAccessTime)
	return
}

_open :: proc(name: string, flags: File_Flags, perm: Permissions) -> (f: ^File, err: Error) {
	mode := uefi.EFI_FILE_MODE_READ
	if flags & {.Write, .Append, .Trunc, .Create} != {} {
		mode |= uefi.EFI_FILE_MODE_WRITE
	}
	attributes: u64
	if .Create in flags {
		if .Excl in flags {
			if existing, open_err := _uefi_open_path(name, uefi.EFI_FILE_MODE_READ, 0); open_err == nil {
				existing.Close(existing)
				return nil, .Exist
			}
		}
		mode |= uefi.EFI_FILE_MODE_CREATE
		if .Write_User not_in perm {
			attributes |= uefi.EFI_FILE_READ_ONLY
		}
	}

	h := _uefi_open_path(name, mode, attributes) or_return
	f, err = _new_file(uintptr(h), name, file_allocator())
	if err != nil {
		h.Close(h)
		return
	}
	impl := (^File_Impl)(f.impl)
	impl.flags    = flags
	impl.writable = mode & uefi.EFI_FILE_MODE_WRITE != 0
	defer if err != nil {
		_close(impl)
		f = nil
	}

	if impl.is_dir && impl.writable {
		err = .Is_Dir
		return
	}
	if .Trunc in flags && !impl.is_dir {
		temp_allocator := TEMP_ALLOCATOR_GUARD({})
		info := _uefi_get_info(h, temp_allocator) or_return
		if info.FileSize != 0 {
			info.FileSize = 0
			_uefi_set_info(h, info) or_return
		}
	}
	return
}

_new_file :: proc(handle: uintptr, name: string, allocator: runtime.Allocator) -> (f: ^File, err: Error) {
	if name == "" || handle == 0 {
		return nil, .Invalid_Path
	}
	impl := new(File_Impl, allocator) or_return
	defer if err != nil {
		delete(impl.name, allocator)
		delete(impl.fullpath, allocator)
		free(impl, allocator)
	}
	impl.allocator = allocator
	impl.handle    = (^uefi.EFI_FILE_PROTOCOL)(handle)
	impl.flags     = {.Read}
	impl.name      = clone_string(name, allocator) or_return
	impl.fullpath  = _get_absolute_path(name, allocator) or_return

	temp_allocator := TEMP_ALLOCATOR_GUARD({ allocator })
	info := _uefi_get_info(impl.handle, temp_allocator) or_return
	impl.is_dir = info.Attribute & uefi.EFI_FILE_DIRECTORY != 0

	impl.file.impl   = impl
	impl.file.stream = {data = impl, procedure = _file_stream_proc}
	return &impl.file, nil
}

_clone :: proc(f: ^File) -> (clone: ^File, err: Error) {
	if f == nil || f.impl == nil {
		return nil, .Invalid_File
	}
	impl := (^File_Impl)(f.impl)
	if impl.handle == nil {
		c := new(File_Impl, file_allocator()) or_return
		c^ = impl^
		c.allocator   = file_allocator()
		c.name        = ""
		c.fullpath    = ""
		c.file.impl   = c
		c.file.stream = {data = c, procedure = _file_stream_proc}
		return &c.file, nil
	}
	clone = _open(impl.fullpath, impl.flags - {.Create, .Excl, .Trunc}, {}) or_return
	c := (^File_Impl)(clone.impl)
	name, name_err := clone_string(impl.name, c.allocator)
	if name_err != nil {
		_close(c)
		return nil, name_err
	}
	delete(c.name, c.allocator)
	c.name = name
	if !impl.is_dir {
		position: u64
		if status := impl.handle.GetPosition(impl.handle, &position); !uefi.is_error(status) {
			c.handle.SetPosition(c.handle, position)
		}
	}
	return
}

_close :: proc(f: ^File_Impl) -> (err: Error) {
	if f == nil {
		return nil
	}
	if f.handle != nil {
		err = _get_platform_error(f.handle.Close(f.handle))
		f.handle = nil
	}
	if f.allocator.procedure == nil {
		return
	}
	delete(f.name, f.allocator)
	delete(f.fullpath, f.allocator)
	free(f, f.allocator)
	return
}

_fd :: proc(f: ^File) -> uintptr {
	if f != nil && f.impl != nil {
		return uintptr((^File_Impl)(f.impl).handle)
	}
	return 0
}

_is_tty :: proc "contextless" (f: ^File) -> bool {
	if f != nil && f.impl != nil {
		return (^File_Impl)(f.impl).handle == nil
	}
	return false
}

_name :: proc(f: ^File) -> string {
	if f != nil && f.impl != nil {
		return (^File_Impl)(f.impl).name
	}
	return ""
}

_sync :: proc(f: ^File) -> Error {
	if f == nil || f.impl == nil {
		return .Invalid_File
	}
	impl := (^File_Impl)(f.impl)
	if impl.handle == nil || !impl.writable {
		return nil
	}
	return _get_platform_error(impl.handle.Flush(impl.handle))
}

_truncate :: proc(f: ^File, size: i64) -> Error {
	if f == nil || f.impl == nil {
		return .Invalid_File
	}
	impl := (^File_Impl)(f.impl)
	if impl.handle == nil {
		return .Unsupported
	}
	if size < 0 {
		return .Invalid_Offset
	}
	if impl.is_dir {
		return .Is_Dir
	}
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	info := _uefi_get_info(impl.handle, temp_allocator) or_return
	info.FileSize = u64(size)
	return _uefi_set_info(impl.handle, info)
}

_remove :: proc(name: string) -> Error {
	h := _uefi_open_path(name, uefi.EFI_FILE_MODE_READ | uefi.EFI_FILE_MODE_WRITE, 0) or_return
	status := h.Delete(h)
	if status == uefi.EFI_SUCCESS {
		return nil
	}
	return _get_platform_error(status)
}

_rename :: proc(old_path, new_path: string) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	old_abs := _get_absolute_path(old_path, temp_allocator) or_return
	new_abs := _get_absolute_path(new_path, temp_allocator) or_return
	old_vol := _volume_name_len(old_abs)
	new_vol := _volume_name_len(new_abs)
	if _uefi_find_volume(old_abs[:old_vol]) != _uefi_find_volume(new_abs[:new_vol]) {
		return .Unsupported
	}
	if strings.equal_fold(old_abs, new_abs) && old_abs == new_abs {
		return nil
	}

	h := _uefi_open_path(old_abs, uefi.EFI_FILE_MODE_READ | uefi.EFI_FILE_MODE_WRITE, 0) or_return
	defer h.Close(h)
	info := _uefi_get_info(h, temp_allocator) or_return

	if !strings.equal_fold(old_abs, new_abs) {
		if existing, open_err := _uefi_open_path(new_abs, uefi.EFI_FILE_MODE_READ | uefi.EFI_FILE_MODE_WRITE, 0); open_err == nil {
			existing_info, info_err := _uefi_get_info(existing, temp_allocator)
			if info_err != nil {
				existing.Close(existing)
				return info_err
			}
			if existing_info.Attribute & uefi.EFI_FILE_DIRECTORY != 0 || info.Attribute & uefi.EFI_FILE_DIRECTORY != 0 {
				existing.Close(existing)
				return .Exist
			}
			if status := existing.Delete(existing); status != uefi.EFI_SUCCESS {
				return _get_platform_error(status)
			}
		}
	}

	wname := _uefi_wstring(_uefi_utf16(new_abs[new_vol:], temp_allocator) or_return)
	size := size_of(uefi.EFI_FILE_INFO) + (len(wname) + 1) * size_of(u16)
	buf := runtime.mem_alloc(size, align_of(uefi.EFI_FILE_INFO), temp_allocator) or_return
	new_info := (^uefi.EFI_FILE_INFO)(raw_data(buf))
	new_info^ = info^
	new_info.Size = u64(size)
	name := ([^]u16)(&new_info.FileName)
	copy(name[:len(wname)], wname)
	name[len(wname)] = 0
	return _uefi_set_info(h, new_info)
}

_link :: proc(old_name, new_name: string) -> Error {
	return .Unsupported
}

_symlink :: proc(old_name, new_name: string) -> Error {
	return .Unsupported
}

_read_link :: proc(name: string, allocator: runtime.Allocator) -> (s: string, err: Error) {
	return "", .Unsupported
}

_chdir :: proc(name: string) -> Error {
	return _set_working_directory(name)
}

_fchdir :: proc(f: ^File) -> Error {
	if f == nil || f.impl == nil {
		return .Invalid_File
	}
	return _set_working_directory((^File_Impl)(f.impl).fullpath)
}

@(private="file")
_uefi_set_read_only :: proc(h: ^uefi.EFI_FILE_PROTOCOL, mode: Permissions) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	info := _uefi_get_info(h, temp_allocator) or_return
	if .Write_User in mode {
		info.Attribute &~= uefi.EFI_FILE_READ_ONLY
	} else {
		info.Attribute |= uefi.EFI_FILE_READ_ONLY
	}
	return _uefi_set_info(h, info)
}

_fchmod :: proc(f: ^File, mode: Permissions) -> Error {
	if f == nil || f.impl == nil {
		return .Invalid_File
	}
	impl := (^File_Impl)(f.impl)
	if impl.handle == nil {
		return .Unsupported
	}
	return _uefi_set_read_only(impl.handle, mode)
}

_chmod :: proc(name: string, mode: Permissions) -> Error {
	h := _uefi_open_path(name, uefi.EFI_FILE_MODE_READ, 0) or_return
	defer h.Close(h)
	return _uefi_set_read_only(h, mode)
}

_fchown :: proc(f: ^File, uid, gid: int) -> Error {
	return .Unsupported
}

_chown :: proc(name: string, uid, gid: int) -> Error {
	return .Unsupported
}

_lchown :: proc(name: string, uid, gid: int) -> Error {
	return .Unsupported
}

@(private="file")
_uefi_set_times :: proc(h: ^uefi.EFI_FILE_PROTOCOL, atime, mtime: time.Time) -> Error {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	info := _uefi_get_info(h, temp_allocator) or_return
	info.CreateTime       = {}
	info.LastAccessTime   = _uefi_time_to_efi(atime)
	info.ModificationTime = _uefi_time_to_efi(mtime)
	return _uefi_set_info(h, info)
}

_chtimes :: proc(name: string, atime, mtime: time.Time) -> Error {
	h := _uefi_open_path(name, uefi.EFI_FILE_MODE_READ | uefi.EFI_FILE_MODE_WRITE, 0) or_return
	defer h.Close(h)
	return _uefi_set_times(h, atime, mtime)
}

_fchtimes :: proc(f: ^File, atime, mtime: time.Time) -> Error {
	if f == nil || f.impl == nil {
		return .Invalid_File
	}
	impl := (^File_Impl)(f.impl)
	if impl.handle == nil {
		return .Unsupported
	}
	return _uefi_set_times(impl.handle, atime, mtime)
}

_exists :: proc(path: string) -> bool {
	h, err := _uefi_open_path(path, uefi.EFI_FILE_MODE_READ, 0)
	if err != nil {
		return false
	}
	h.Close(h)
	return true
}

@(private="file")
_uefi_file_size :: proc(h: ^uefi.EFI_FILE_PROTOCOL) -> (size: i64, err: Error) {
	temp_allocator := TEMP_ALLOCATOR_GUARD({})
	info := _uefi_get_info(h, temp_allocator) or_return
	return i64(info.FileSize), nil
}

@(private="file")
_uefi_read_error :: proc(h: ^uefi.EFI_FILE_PROTOCOL, status: uefi.EFI_STATUS) -> Error {
	if status == uefi.EFI_DEVICE_ERROR {
		position: u64
		if !uefi.is_error(h.GetPosition(h, &position)) {
			if size, err := _uefi_file_size(h); err == nil && i64(position) >= size {
				return .EOF
			}
		}
	}
	return _get_platform_error(status)
}

@(private="file")
_uefi_read_at :: proc(h: ^uefi.EFI_FILE_PROTOCOL, p: []byte, offset: i64) -> (n: i64, err: Error) {
	if offset < 0 {
		return 0, .Invalid_Offset
	}
	if len(p) == 0 {
		return
	}
	position: u64
	if status := h.GetPosition(h, &position); uefi.is_error(status) {
		return 0, _get_platform_error(status)
	}
	defer h.SetPosition(h, position)
	if status := h.SetPosition(h, u64(offset)); uefi.is_error(status) {
		return 0, _get_platform_error(status)
	}
	rest := p
	for len(rest) > 0 {
		size := uint(len(rest))
		if status := h.Read(h, &size, raw_data(rest)); uefi.is_error(status) {
			err = _uefi_read_error(h, status)
			return
		}
		if size == 0 {
			err = .EOF
			return
		}
		n += i64(size)
		rest = rest[size:]
	}
	return
}

@(private="file")
_uefi_write :: proc(h: ^uefi.EFI_FILE_PROTOCOL, p: []byte) -> (n: i64, err: Error) {
	if len(p) == 0 {
		return
	}
	size := uint(len(p))
	status := h.Write(h, &size, raw_data(p))
	n = i64(size)
	if uefi.is_error(status) {
		err = _get_platform_error(status)
	} else if int(size) < len(p) {
		err = .Short_Write
	}
	return
}

@(private="file")
_uefi_write_at :: proc(h: ^uefi.EFI_FILE_PROTOCOL, p: []byte, offset: i64) -> (n: i64, err: Error) {
	if offset < 0 {
		return 0, .Invalid_Offset
	}
	position: u64
	if status := h.GetPosition(h, &position); uefi.is_error(status) {
		return 0, _get_platform_error(status)
	}
	defer h.SetPosition(h, position)
	if status := h.SetPosition(h, u64(offset)); uefi.is_error(status) {
		return 0, _get_platform_error(status)
	}
	return _uefi_write(h, p)
}

@(private="file")
_uefi_stdin_read :: proc(p: []byte) -> (n: i64, err: Error) {
	@(static) line: [1024]u8
	@(static) start, end: int

	if start == end {
		start, end = 0, 0
		con_in := uefi.system_table.ConIn
		if con_in == nil {
			return 0, .EOF
		}
		read_loop: for {
			index: uint
			event := con_in.WaitForKey
			uefi.boot_services.WaitForEvent(1, &event, &index)
			key: uefi.EFI_INPUT_KEY
			if uefi.is_error(con_in.ReadKeyStroke(con_in, &key)) {
				continue
			}
			switch c := rune(key.UnicodeChar); c {
			case 0:
			case '\r', '\n':
				runtime.uefi_console_write({'\n'}, .Stdout)
				if end < len(line) {
					line[end] = '\n'
					end += 1
				}
				break read_loop
			case 4:
				if end == 0 {
					return 0, .EOF
				}
				break read_loop
			case 8:
				if end > 0 {
					end -= 1
					for end > 0 && line[end] & 0xc0 == 0x80 {
						end -= 1
					}
					runtime.uefi_console_write({8, ' ', 8}, .Stdout)
				}
			case:
				bytes, w := runtime.encode_rune(c)
				if end + w < len(line) {
					copy(line[end:], bytes[:w])
					runtime.uefi_console_write(bytes[:w], .Stdout)
					end += w
				}
			}
		}
	}
	m := copy(p, line[start:end])
	start += m
	return i64(m), nil
}

@(private="file")
_uefi_console_stream_proc :: proc(f: ^File_Impl, mode: File_Stream_Mode, p: []byte, allocator: runtime.Allocator) -> (n: i64, err: Error) {
	#partial switch mode {
	case .Read:
		if !f.stdin {
			return 0, .Unsupported
		}
		if len(p) == 0 {
			return
		}
		return _uefi_stdin_read(p)
	case .Write:
		console, is_console := f.console.?
		if !is_console {
			return 0, .Unsupported
		}
		written, ok := runtime.uefi_console_write(p, console)
		return i64(written), nil if ok else .Unknown
	case .Flush:
		return
	case .Close, .Destroy:
		err = _close(f)
		return
	case .Query:
		return io.query_utility({.Read, .Write, .Flush, .Close, .Destroy, .Query})
	case .Fstat:
		err = file_stream_fstat_utility(f, p, allocator)
		return
	}
	return 0, .Unsupported
}

@(private="package")
_file_stream_proc :: proc(stream_data: rawptr, mode: File_Stream_Mode, p: []byte, offset: i64, whence: io.Seek_From, allocator: runtime.Allocator) -> (n: i64, err: Error) {
	f := (^File_Impl)(stream_data)
	h := f.handle
	if h == nil {
		return _uefi_console_stream_proc(f, mode, p, allocator)
	}

	switch mode {
	case .Read:
		if f.is_dir {
			return 0, .Is_Dir
		}
		if .Read not_in f.flags {
			return 0, .Permission_Denied
		}
		if len(p) == 0 {
			return
		}
		size := uint(len(p))
		if status := h.Read(h, &size, raw_data(p)); uefi.is_error(status) {
			return 0, _uefi_read_error(h, status)
		}
		n = i64(size)
		if n == 0 {
			err = .EOF
		}
		return

	case .Read_At:
		if f.is_dir {
			return 0, .Is_Dir
		}
		if .Read not_in f.flags {
			return 0, .Permission_Denied
		}
		return _uefi_read_at(h, p, offset)

	case .Write:
		if f.is_dir {
			return 0, .Is_Dir
		}
		if .Append in f.flags {
			h.SetPosition(h, max(u64))
		}
		return _uefi_write(h, p)

	case .Write_At:
		if f.is_dir {
			return 0, .Is_Dir
		}
		return _uefi_write_at(h, p, offset)

	case .Seek:
		target: i64
		switch whence {
		case .Start:
			target = offset
		case .Current:
			position: u64
			if status := h.GetPosition(h, &position); uefi.is_error(status) {
				return 0, _get_platform_error(status)
			}
			target = i64(position) + offset
		case .End:
			size := _uefi_file_size(h) or_return
			target = size + offset
		case:
			return 0, .Invalid_Whence
		}
		if target < 0 {
			return 0, .Invalid_Offset
		}
		if status := h.SetPosition(h, u64(target)); uefi.is_error(status) {
			return 0, _get_platform_error(status)
		}
		return target, nil

	case .Size:
		return _uefi_file_size(h)

	case .Flush:
		err = _sync(&f.file)
		return

	case .Close, .Destroy:
		err = _close(f)
		return

	case .Query:
		return io.query_utility({.Read, .Read_At, .Write, .Write_At, .Seek, .Size, .Flush, .Close, .Destroy, .Query})

	case .Fstat:
		err = file_stream_fstat_utility(f, p, allocator)
		return

	case:
		return 0, .Unsupported
	}
}
