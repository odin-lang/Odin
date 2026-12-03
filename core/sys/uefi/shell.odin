#+build uefi
package sys_uefi

EFI_SHELL_PROTOCOL_GUID            :: EFI_GUID{0x6302d008, 0x7f9b, 0x4f30, {0x87, 0xac, 0x60, 0xc9, 0xfe, 0xf5, 0xda, 0x4e}}
EFI_SHELL_PARAMETERS_PROTOCOL_GUID :: EFI_GUID{0x752f3136, 0x4e16, 0x4fdc, {0xa2, 0x2a, 0xe5, 0xf4, 0x68, 0x12, 0xf4, 0xca}}

EFI_SHELL_MAJOR_VERSION :: UINT32(2)
EFI_SHELL_MINOR_VERSION :: UINT32(2)

SHELL_FILE_HANDLE :: distinct rawptr

EFI_DEVICE_NAME_FLAGS       :: UINT32
EFI_SHELL_DEVICE_NAME_FLAGS :: EFI_DEVICE_NAME_FLAGS

EFI_DEVICE_NAME_USE_COMPONENT_NAME :: EFI_DEVICE_NAME_FLAGS(0x00000001)
EFI_DEVICE_NAME_USE_DEVICE_PATH    :: EFI_DEVICE_NAME_FLAGS(0x00000002)

EFI_LIST_ENTRY :: struct {
	Flink: ^EFI_LIST_ENTRY,
	Blink: ^EFI_LIST_ENTRY,
}

EFI_SHELL_FILE_INFO :: struct {
	Link:     EFI_LIST_ENTRY,
	Status:   EFI_STATUS,
	FullName: cstring16,
	FileName: cstring16,
	Handle:   SHELL_FILE_HANDLE,
	Info:     ^EFI_FILE_INFO,
}

EFI_SHELL_EXECUTE                        :: #type proc "system" (ParentImageHandle: ^EFI_HANDLE, CommandLine: cstring16, Environment: [^]cstring16, StatusCode: ^EFI_STATUS) -> EFI_STATUS
EFI_SHELL_GET_ENV                        :: #type proc "system" (Name: cstring16) -> cstring16
EFI_SHELL_SET_ENV                        :: #type proc "system" (Name: cstring16, Value: cstring16, Volatile: BOOLEAN) -> EFI_STATUS
EFI_SHELL_GET_ALIAS                      :: #type proc "system" (Alias: cstring16, Volatile: ^BOOLEAN) -> cstring16
EFI_SHELL_SET_ALIAS                      :: #type proc "system" (Command: cstring16, Alias: cstring16, Replace: BOOLEAN, Volatile: BOOLEAN) -> EFI_STATUS
EFI_SHELL_GET_HELP_TEXT                  :: #type proc "system" (Command: cstring16, Sections: cstring16, HelpText: ^cstring16) -> EFI_STATUS
EFI_SHELL_GET_DEVICE_PATH_FROM_MAP       :: #type proc "system" (Mapping: cstring16) -> ^EFI_DEVICE_PATH_PROTOCOL
EFI_SHELL_GET_MAP_FROM_DEVICE_PATH       :: #type proc "system" (DevicePath: ^^EFI_DEVICE_PATH_PROTOCOL) -> cstring16
EFI_SHELL_GET_DEVICE_PATH_FROM_FILE_PATH :: #type proc "system" (Path: cstring16) -> ^EFI_DEVICE_PATH_PROTOCOL
EFI_SHELL_GET_FILE_PATH_FROM_DEVICE_PATH :: #type proc "system" (Path: ^EFI_DEVICE_PATH_PROTOCOL) -> cstring16
EFI_SHELL_SET_MAP                        :: #type proc "system" (DevicePath: ^EFI_DEVICE_PATH_PROTOCOL, Mapping: cstring16) -> EFI_STATUS
EFI_SHELL_GET_CUR_DIR                    :: #type proc "system" (FileSystemMapping: cstring16) -> cstring16
EFI_SHELL_SET_CUR_DIR                    :: #type proc "system" (FileSystem: cstring16, Dir: cstring16) -> EFI_STATUS
EFI_SHELL_OPEN_FILE_LIST                 :: #type proc "system" (Path: cstring16, OpenMode: UINT64, FileList: ^^EFI_SHELL_FILE_INFO) -> EFI_STATUS
EFI_SHELL_FREE_FILE_LIST                 :: #type proc "system" (FileList: ^^EFI_SHELL_FILE_INFO) -> EFI_STATUS
EFI_SHELL_REMOVE_DUP_IN_FILE_LIST        :: #type proc "system" (FileList: ^^EFI_SHELL_FILE_INFO) -> EFI_STATUS
EFI_SHELL_BATCH_IS_ACTIVE                :: #type proc "system" () -> BOOLEAN
EFI_SHELL_IS_ROOT_SHELL                  :: #type proc "system" () -> BOOLEAN
EFI_SHELL_ENABLE_PAGE_BREAK              :: #type proc "system" ()
EFI_SHELL_DISABLE_PAGE_BREAK             :: #type proc "system" ()
EFI_SHELL_GET_PAGE_BREAK                 :: #type proc "system" () -> BOOLEAN
EFI_SHELL_GET_DEVICE_NAME                :: #type proc "system" (DeviceHandle: EFI_HANDLE, Flags: EFI_SHELL_DEVICE_NAME_FLAGS, Language: cstring, BestDeviceName: ^cstring16) -> EFI_STATUS
EFI_SHELL_GET_FILE_INFO                  :: #type proc "system" (FileHandle: SHELL_FILE_HANDLE) -> ^EFI_FILE_INFO
EFI_SHELL_SET_FILE_INFO                  :: #type proc "system" (FileHandle: SHELL_FILE_HANDLE, FileInfo: ^EFI_FILE_INFO) -> EFI_STATUS
EFI_SHELL_OPEN_FILE_BY_NAME              :: #type proc "system" (FileName: cstring16, FileHandle: ^SHELL_FILE_HANDLE, OpenMode: UINT64) -> EFI_STATUS
EFI_SHELL_CLOSE_FILE                     :: #type proc "system" (FileHandle: SHELL_FILE_HANDLE) -> EFI_STATUS
EFI_SHELL_CREATE_FILE                    :: #type proc "system" (FileName: cstring16, FileAttribs: UINT64, FileHandle: ^SHELL_FILE_HANDLE) -> EFI_STATUS
EFI_SHELL_READ_FILE                      :: #type proc "system" (FileHandle: SHELL_FILE_HANDLE, ReadSize: ^UINTN, Buffer: rawptr) -> EFI_STATUS
EFI_SHELL_WRITE_FILE                     :: #type proc "system" (FileHandle: SHELL_FILE_HANDLE, BufferSize: ^UINTN, Buffer: rawptr) -> EFI_STATUS
EFI_SHELL_DELETE_FILE                    :: #type proc "system" (FileHandle: SHELL_FILE_HANDLE) -> EFI_STATUS
EFI_SHELL_DELETE_FILE_BY_NAME            :: #type proc "system" (FileName: cstring16) -> EFI_STATUS
EFI_SHELL_GET_FILE_POSITION              :: #type proc "system" (FileHandle: SHELL_FILE_HANDLE, Position: ^UINT64) -> EFI_STATUS
EFI_SHELL_SET_FILE_POSITION              :: #type proc "system" (FileHandle: SHELL_FILE_HANDLE, Position: UINT64) -> EFI_STATUS
EFI_SHELL_FLUSH_FILE                     :: #type proc "system" (FileHandle: SHELL_FILE_HANDLE) -> EFI_STATUS
EFI_SHELL_FIND_FILES                     :: #type proc "system" (FilePattern: cstring16, FileList: ^^EFI_SHELL_FILE_INFO) -> EFI_STATUS
EFI_SHELL_FIND_FILES_IN_DIR              :: #type proc "system" (FileDirHandle: SHELL_FILE_HANDLE, FileList: ^^EFI_SHELL_FILE_INFO) -> EFI_STATUS
EFI_SHELL_GET_FILE_SIZE                  :: #type proc "system" (FileHandle: SHELL_FILE_HANDLE, Size: ^UINT64) -> EFI_STATUS
EFI_SHELL_OPEN_ROOT                      :: #type proc "system" (DevicePath: ^EFI_DEVICE_PATH_PROTOCOL, FileHandle: ^SHELL_FILE_HANDLE) -> EFI_STATUS
EFI_SHELL_OPEN_ROOT_BY_HANDLE            :: #type proc "system" (DeviceHandle: EFI_HANDLE, FileHandle: ^SHELL_FILE_HANDLE) -> EFI_STATUS
EFI_SHELL_REGISTER_GUID_NAME             :: #type proc "system" (Guid: ^EFI_GUID, GuidName: cstring16) -> EFI_STATUS
EFI_SHELL_GET_GUID_NAME                  :: #type proc "system" (Guid: ^EFI_GUID, GuidName: ^cstring16) -> EFI_STATUS
EFI_SHELL_GET_GUID_FROM_NAME             :: #type proc "system" (GuidName: cstring16, Guid: ^EFI_GUID) -> EFI_STATUS
EFI_SHELL_GET_ENV_EX                     :: #type proc "system" (Name: cstring16, Attributes: ^UINT32) -> cstring16

EFI_SHELL_PROTOCOL :: struct {
	Execute:                   EFI_SHELL_EXECUTE,
	GetEnv:                    EFI_SHELL_GET_ENV,
	SetEnv:                    EFI_SHELL_SET_ENV,
	GetAlias:                  EFI_SHELL_GET_ALIAS,
	SetAlias:                  EFI_SHELL_SET_ALIAS,
	GetHelpText:               EFI_SHELL_GET_HELP_TEXT,
	GetDevicePathFromMap:      EFI_SHELL_GET_DEVICE_PATH_FROM_MAP,
	GetMapFromDevicePath:      EFI_SHELL_GET_MAP_FROM_DEVICE_PATH,
	GetDevicePathFromFilePath: EFI_SHELL_GET_DEVICE_PATH_FROM_FILE_PATH,
	GetFilePathFromDevicePath: EFI_SHELL_GET_FILE_PATH_FROM_DEVICE_PATH,
	SetMap:                    EFI_SHELL_SET_MAP,
	GetCurDir:                 EFI_SHELL_GET_CUR_DIR,
	SetCurDir:                 EFI_SHELL_SET_CUR_DIR,
	OpenFileList:              EFI_SHELL_OPEN_FILE_LIST,
	FreeFileList:              EFI_SHELL_FREE_FILE_LIST,
	RemoveDupInFileList:       EFI_SHELL_REMOVE_DUP_IN_FILE_LIST,
	BatchIsActive:             EFI_SHELL_BATCH_IS_ACTIVE,
	IsRootShell:               EFI_SHELL_IS_ROOT_SHELL,
	EnablePageBreak:           EFI_SHELL_ENABLE_PAGE_BREAK,
	DisablePageBreak:          EFI_SHELL_DISABLE_PAGE_BREAK,
	GetPageBreak:              EFI_SHELL_GET_PAGE_BREAK,
	GetDeviceName:             EFI_SHELL_GET_DEVICE_NAME,
	GetFileInfo:               EFI_SHELL_GET_FILE_INFO,
	SetFileInfo:               EFI_SHELL_SET_FILE_INFO,
	OpenFileByName:            EFI_SHELL_OPEN_FILE_BY_NAME,
	CloseFile:                 EFI_SHELL_CLOSE_FILE,
	CreateFile:                EFI_SHELL_CREATE_FILE,
	ReadFile:                  EFI_SHELL_READ_FILE,
	WriteFile:                 EFI_SHELL_WRITE_FILE,
	DeleteFile:                EFI_SHELL_DELETE_FILE,
	DeleteFileByName:          EFI_SHELL_DELETE_FILE_BY_NAME,
	GetFilePosition:           EFI_SHELL_GET_FILE_POSITION,
	SetFilePosition:           EFI_SHELL_SET_FILE_POSITION,
	FlushFile:                 EFI_SHELL_FLUSH_FILE,
	FindFiles:                 EFI_SHELL_FIND_FILES,
	FindFilesInDir:            EFI_SHELL_FIND_FILES_IN_DIR,
	GetFileSize:               EFI_SHELL_GET_FILE_SIZE,
	OpenRoot:                  EFI_SHELL_OPEN_ROOT,
	OpenRootByHandle:          EFI_SHELL_OPEN_ROOT_BY_HANDLE,
	ExecutionBreak:            EFI_EVENT,
	MajorVersion:              UINT32,
	MinorVersion:              UINT32,
	RegisterGuidName:          EFI_SHELL_REGISTER_GUID_NAME,
	GetGuidName:               EFI_SHELL_GET_GUID_NAME,
	GetGuidFromName:           EFI_SHELL_GET_GUID_FROM_NAME,
	GetEnvEx:                  EFI_SHELL_GET_ENV_EX,
}

EFI_SHELL_PARAMETERS_PROTOCOL :: struct {
	Argv:   [^]cstring16,
	Argc:   UINTN,
	StdIn:  SHELL_FILE_HANDLE,
	StdOut: SHELL_FILE_HANDLE,
	StdErr: SHELL_FILE_HANDLE,
}
