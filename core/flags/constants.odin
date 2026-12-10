package flags

import "core:time"

/*
Controls whether command-line usage and errors emit ANSI color.
*/
Color_Mode :: enum {
	Never,  // Never emit ANSI escape sequences.
	Auto,   // Emit ANSI sequences only for terminal streams without NO_COLOR.
	Always, // Emit ANSI sequences regardless of the stream or NO_COLOR.
}

// Set to true to compile with support for core named types disabled, as a
// fallback in the event your platform does not support one of the types, or
// you have no need for them and want a smaller binary.
NO_CORE_NAMED_TYPES :: #config(ODIN_CORE_FLAGS_NO_CORE_NAMED_TYPES, false)

// Override support for parsing `time` types.
IMPORTING_TIME      :: #config(ODIN_CORE_FLAGS_USE_TIME, time.IS_SUPPORTED)

// Override support for parsing `net` types.
IMPORTING_NET       :: #config(ODIN_CORE_FLAGS_USE_NET, ODIN_OS == .Windows || ODIN_OS == .Linux || ODIN_OS == .Darwin || ODIN_OS == .FreeBSD || ODIN_OS == .NetBSD || ODIN_OS == .OpenBSD)

TAG_ARGS          :: "args"
SUBTAG_NAME       :: "name"
SUBTAG_POS        :: "pos"
SUBTAG_REQUIRED   :: "required"
SUBTAG_HIDDEN     :: "hidden"
SUBTAG_MANIFOLD   :: "manifold"
SUBTAG_FILE       :: "file"
SUBTAG_PERMS      :: "perms"
SUBTAG_INDISTINCT :: "indistinct"
SUBTAG_SHORT      :: "short"
SUBTAG_COLOR      :: "color"

TAG_USAGE         :: "usage"

UNDOCUMENTED_FLAG :: "<This flag has not been documented yet.>"

INTERNAL_OVERFLOW_FLAG   :: #config(ODIN_CORE_FLAGS_OVERFLOW_FLAG, "overflow")

RESERVED_HELP_FLAG       :: "help"
RESERVED_HELP_FLAG_SHORT :: "h"

// If there are more than this number of flags in total, only the required and
// positional flags will be shown in the one-line usage summary.
ONE_LINE_FLAG_CUTOFF_COUNT :: 16
