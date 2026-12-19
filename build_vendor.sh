#!/bin/sh

# Build the .a files if they don't already exist

OVERRIDE=false
if [ "$1" = "--override" ]; then
	OVERRIDE=true
fi

has_static_libs() {
	if [ "$OVERRIDE" == true ]; then
		return 1
	fi

	ls "$1"/*.a >/dev/null 2>&1
}

if ! has_static_libs "vendor/stb/lib"; then
	(
		cd vendor/stb/src
		./build_stb.sh
	)
fi

if ! has_static_libs "vendor/miniaudio/lib"; then
	(
		cd vendor/miniaudio/src
		./build_miniaudio.sh
	)
fi

if ! has_static_libs "vendor/cgltf/lib"; then
	(
		cd vendor/cgltf/src
		./build_cgltf.sh
	)
fi

if ! has_static_libs "vendor/kb_text_shape/lib"; then
	(
		cd vendor/kb_text_shape/src
		./build_unix.sh
	)
fi
