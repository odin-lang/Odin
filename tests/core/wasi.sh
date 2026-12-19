#!/usr/bin/env bash
set -eu

cd "$(dirname "$0")/../.."
ROOT="$(pwd -P)"
FLAGS="-build-mode:test -target:wasi_wasm32 -vet -vet-tabs -strict-style -vet-style -warnings-as-errors -disallow-do -define:ODIN_TEST_FANCY=false -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
JOBS=4

SPEED_PACKAGES="
	compress
	crypto/wycheproof
	crypto
	crypto/x509_limbo
	crypto/noise
"

NORMAL_PACKAGES="
	bytes
	container
	crypto/bigint
	crypto/x509
	diff
	encoding/asn1
	encoding/base32
	encoding/base64
	encoding/cbor
	encoding/csv
	encoding/endian
	encoding/entity
	encoding/hex
	encoding/hxa
	encoding/ini
	encoding/json
	encoding/json/differential
	encoding/json/user_unmarshaler
	encoding/pem
	encoding/uuid
	encoding/varint
	encoding/xml
	flags
	fmt
	hash
	image
	io
	math
	math/big
	math/big_cutoffs
	math/bits
	math/cmplx
	math/ease
	math/fixed
	math/linalg
	math/linalg/glsl
	math/linalg/hlsl
	math/noise
	math/rand
	mem
	odin
	os
	path/filepath
	reflect
	runtime
	slice
	sort
	strconv
	strings
	terminal/ansi
	text/edit
	text/i18n
	text/match
	text/regex
	text/scanner
	time
	unicode
"

./tests/core/download_assets.sh

TEMP="$(mktemp -d)"
trap 'rm -rf "$TEMP"' EXIT

run_package() {
	local dir="$TEMP/${1//\//_}"
	local flags="$2"
	if grep -qs ODIN_TEST_SLIM "tests/core/$1"/*.odin; then
		flags="$flags -define:ODIN_TEST_SLIM=true"
	fi
	mkdir -p "$dir/tmp"
	if ./odin build "tests/core/$1" $FLAGS $flags -out:"$dir/test.wasm" > "$dir/log" 2>&1 &&
	   wasmtime run --dir "$ROOT::$ROOT" --dir /usr/share/zoneinfo::/usr/share/zoneinfo --dir "$dir/tmp::/tmp" --dir "$dir/tmp::." "$dir/test.wasm" >> "$dir/log" 2>&1; then
		echo "tests/core/$1: ok"
	else
		echo "$1" > "$dir/failed"
		echo "tests/core/$1: FAILED"
		cat "$dir/log"
	fi
}

run_all() {
	for package in $1; do
		while [ "$(jobs -rp | wc -l)" -ge $JOBS ]; do
			wait -n || true
		done
		run_package "$package" "$2" &
	done
}

run_all "$SPEED_PACKAGES" -o:speed
run_all "$NORMAL_PACKAGES" ""
wait

FAILED="$(cat "$TEMP"/*/failed 2>/dev/null | tr '\n' ' ')"
if [ -n "$FAILED" ]; then
	echo "Failed: $FAILED"
	exit 1
fi
