#+private
package os

Read_Directory_Iterator_Impl :: struct {}

@(require_results)
_read_directory_iterator :: proc(it: ^Read_Directory_Iterator) -> (fi: File_Info, index: int, ok: bool) {
	return
}

_read_directory_iterator_init :: proc(it: ^Read_Directory_Iterator, f: ^File) {
	read_directory_iterator_set_error(it, "", .Unsupported)
}

_read_directory_iterator_destroy :: proc(it: ^Read_Directory_Iterator) {
}
