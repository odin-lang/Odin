#!/usr/bin/env bash
set -eu

cd "$(dirname "$0")/../.."
FLAGS="-build-mode:test -target:uefi_amd64 -vet -vet-tabs -strict-style -vet-style -warnings-as-errors -disallow-do -define:ODIN_TEST_FANCY=false -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
TIMEOUT="${UEFI_TIMEOUT:-300}"
QEMU="${QEMU:-qemu-system-x86_64}"

NORMAL_PACKAGES="
	sys/info
	archive/sevenz
	archive/tar
	archive/zip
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
	io
	math/big
	math/big_cutoffs
	math/bits
	math/fixed
	math/linalg/hlsl
	math/noise
	mem
	odin
	os
	path/filepath
	reflect
	runtime
	simd
	sort
	strconv
	strings
	sys/uefi
	terminal/ansi
	text/edit
	text/i18n
	text/match
	text/regex
	text/scanner
	time
	unicode
"

SPEED_PACKAGES="
	compress
	crypto
	crypto/noise
	crypto/wycheproof
	crypto/x509_limbo
	slice
"

if [ -z "${OVMF_CODE:-}" ]; then
	QEMU_SHARE="$(dirname "$(command -v "$QEMU")")/../share/qemu"
	for pair in \
		"/usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_VARS_4M.fd" \
		"/usr/share/OVMF/OVMF_CODE.fd /usr/share/OVMF/OVMF_VARS.fd" \
		"$QEMU_SHARE/edk2-x86_64-code.fd $QEMU_SHARE/edk2-i386-vars.fd" \
		"/usr/share/qemu/edk2-x86_64-code.fd /usr/share/qemu/edk2-i386-vars.fd"
	do
		read -r code vars <<< "$pair"
		if [ -f "$code" ] && [ -f "$vars" ]; then
			OVMF_CODE="$code"
			OVMF_VARS="$vars"
			break
		fi
	done
fi
if [ -z "${OVMF_CODE:-}" ]; then
	echo "No edk2 firmware found; set OVMF_CODE and OVMF_VARS."
	exit 1
fi

if [ -z "${UEFI_SHELL:-}" ] && [ -f /usr/share/efi-shell-x64/shellx64.efi ]; then
	UEFI_SHELL=/usr/share/efi-shell-x64/shellx64.efi
fi

ACCEL="${UEFI_QEMU_ACCEL:-}"
if [ -z "$ACCEL" ] && [ -w /dev/kvm ]; then
	ACCEL="-accel kvm -accel tcg"
fi
SKIP_PACKAGES=""
case "$ACCEL" in
	*kvm*|*hvf*|*whpx*) ;;
	*) if [ $# -eq 0 ]; then SKIP_PACKAGES="archive/sevenz archive/zip compress crypto crypto/wycheproof diff encoding/json/differential math/big slice"; fi;;
esac

TEMP="$(mktemp -d)"
QEMU_PID=""
trap '[ -n "$QEMU_PID" ] && kill "$QEMU_PID" 2>/dev/null; rm -rf "$TEMP"' EXIT
ROOT="$(pwd -P)"
printf '@echo -off\r\nset TZDIR %s\\tests\\core\\assets\\TZif\r\nfs1:\r\necho ODIN_TEST_START\r\nfs0:\\test.efi\r\necho ODIN_TEST_END %%lasterror%%\r\nreset -s\r\n' "${ROOT//\//\\}" > "$TEMP/startup.nsh"

mformat -i "$TEMP/assets.img" -C -F -T 2097152 -v ODINASSETS ::
dir=""
for part in $(echo "${ROOT#/}" | tr '/' ' '); do
	dir="$dir/$part"
	mmd -i "$TEMP/assets.img" "::$dir"
done
mmd -i "$TEMP/assets.img" "::$dir/tests"
mcopy -s -i "$TEMP/assets.img" base core vendor examples "::$dir/"
mcopy -s -i "$TEMP/assets.img" tests/core "::$dir/tests/"
FAILED=""

run_package() {
	echo "tests/core/$1"
	case " $(echo $SKIP_PACKAGES) " in
		*" $1 "*) echo "  SKIP (no hardware acceleration)"; return 0;;
	esac
	rm -f "$TEMP/test.efi" "$TEMP/test.img" "$TEMP/test.log" "$TEMP/qemu.log"
	cp "$OVMF_VARS" "$TEMP/vars.fd"
	chmod u+w "$TEMP/vars.fd"
	if ! ./odin build "tests/core/$1" $FLAGS $2 -out:"$TEMP/test.efi"; then
		echo "  BUILD FAILED"
		FAILED="$FAILED $1"
		return 0
	fi
	mformat -i "$TEMP/test.img" -C -T 131072 -v ODINTEST ::
	mcopy -i "$TEMP/test.img" "$TEMP/test.efi" "$TEMP/startup.nsh" ::/
	if [ -n "${UEFI_SHELL:-}" ]; then
		mmd -i "$TEMP/test.img" ::/EFI ::/EFI/BOOT
		mcopy -i "$TEMP/test.img" "$UEFI_SHELL" ::/EFI/BOOT/BOOTX64.EFI
	fi

	"$QEMU" -machine q35 -m 2048 $ACCEL -display none -monitor none -serial file:"$TEMP/test.log" -no-reboot -net none \
		-d cpu_reset,guest_errors -D "$TEMP/qemu.log" \
		-device virtio-rng-pci \
		-drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
		-drive if=pflash,format=raw,file="$TEMP/vars.fd" \
		-drive if=virtio,format=raw,file="$TEMP/test.img" \
		-drive if=virtio,format=raw,file="$TEMP/assets.img" \
		${UEFI_QEMU_FLAGS:-} &
	QEMU_PID=$!

	result=TIMEOUT
	for _ in $(seq "$TIMEOUT"); do
		sleep 1
		if grep -q "ODIN_TEST_RESULT" "$TEMP/test.log" 2>/dev/null; then
			result=DONE
			break
		fi
		if grep -q "X64 Exception Type" "$TEMP/test.log" 2>/dev/null; then
			result=CRASH
			break
		fi
		if ! kill -0 "$QEMU_PID" 2>/dev/null; then
			result=EXITED
			break
		fi
	done
	if [ "$result" = DONE ]; then
		for _ in 1 2 3; do
			kill -0 "$QEMU_PID" 2>/dev/null || break
			sleep 1
		done
	fi
	kill "$QEMU_PID" 2>/dev/null || true
	status=0
	wait "$QEMU_PID" 2>/dev/null || status=$?
	QEMU_PID=""

	line="$(grep -a "ODIN_TEST_RESULT" "$TEMP/test.log" | tr -d '\r' || true)"
	if [ "$result" = EXITED ] && [ -n "$line" ]; then
		result=DONE
	fi
	if [ -n "$line" ]; then
		echo "$line"
	fi
	if [ "$result" = DONE ]; then
		case "$line" in
			*" fail=0"*)
				if [ "$1" = sys/info ]; then cat "$TEMP/test.log"; echo; fi
				return 0;;
		esac
		result=FAIL
	fi
	echo "  $result (QEMU exit status $status)"
	cat "$TEMP/test.log"
	echo
	if [ -s "$TEMP/qemu.log" ]; then
		echo "QEMU log:"
		cat "$TEMP/qemu.log"
	fi
	FAILED="$FAILED $1"
}

if [ $# -gt 0 ]; then
	for package in "$@"; do
		case " $(echo $SPEED_PACKAGES) " in
			*" $package "*) run_package "$package" -o:speed;;
			*)              run_package "$package" "";;
		esac
	done
else
	for package in $NORMAL_PACKAGES; do
		run_package "$package" ""
	done
	for package in $SPEED_PACKAGES; do
		run_package "$package" -o:speed
	done
fi

if [ -n "$FAILED" ]; then
	echo "Failed:$FAILED"
	exit 1
fi
