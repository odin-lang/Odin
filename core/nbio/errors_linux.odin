#+private
package nbio

import "core:sys/linux"

PLATFORM_ERR_UNSUPPORTED       :: linux.Errno.ENOSYS
PLATFORM_ERR_ALLOCATION_FAILED :: linux.Errno.ENOMEM
PLATFORM_ERR_TIMEOUT           :: linux.Errno.ECANCELED
PLATFORM_ERR_INVALID_ARGUMENT  :: linux.Errno.EINVAL
PLATFORM_ERR_OVERFLOW          :: linux.Errno.E2BIG
PLATFORM_ERR_NOT_FOUND         :: linux.Errno.ENOENT
PLATFORM_ERR_NOT_A_DIRECTORY   :: linux.Errno.ENOTDIR
PLATFORM_ERR_EXISTS            :: linux.Errno.EEXIST
PLATFORM_ERR_PERMISSION_DENIED :: linux.Errno.EPERM
PLATFORM_ERR_EOF               :: -100 // There is no EOF errno, we use negative for our own error codes.
PLATFORM_ERR_CANCELED          :: -101 // ECANCELED is used by PLATFORM_ERR_TIMEOUT on Linux.

_Platform_Error :: linux.Errno

_fs_error :: proc "contextless" (errno: linux.Errno) -> FS_Error {
	#partial switch errno {
	case .EPERM, .EACCES:
		return .Permission_Denied
	}
	return FS_Error(errno)
}
