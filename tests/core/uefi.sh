#!/usr/bin/env bash
set -eu

cd "$(dirname "$0")/../.."
FLAGS="-build-mode:test -target:uefi_amd64 -o:speed -vet -vet-tabs -strict-style -vet-style -warnings-as-errors -disallow-do -define:ODIN_TEST_FANCY=false -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"
TIMEOUT="${UEFI_TIMEOUT:-300}"
JOBS="${UEFI_JOBS:-4}"
QEMU="${QEMU:-qemu-system-x86_64}"

PACKAGES="
	sys/info
	compress
	archive/zip
	archive/sevenz
	slice
	math/big
	encoding/json/differential
	crypto/wycheproof
	diff
	odin
	crypto
	archive/tar
	bytes
	container
	crypto/bigint
	crypto/noise
	crypto/x509
	crypto/x509_limbo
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
	encoding/json/user_unmarshaler
	encoding/pem
	encoding/uuid
	encoding/varint
	encoding/xml
	flags
	fmt
	hash
	io
	math/big_cutoffs
	math/bits
	math/fixed
	math/linalg/hlsl
	math/noise
	mem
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
trap 'kill $(jobs -p) $(cat "$TEMP"/*/qemu.pid 2>/dev/null) 2>/dev/null || true; rm -rf "$TEMP"' EXIT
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

run_package() {
	local dir="$2"
	echo "tests/core/$1"
	case " $(echo $SKIP_PACKAGES) " in
		*" $1 "*) echo "  SKIP (no hardware acceleration)"; return 0;;
	esac
	local start=$SECONDS
	cp "$OVMF_VARS" "$dir/vars.fd"
	chmod u+w "$dir/vars.fd"
	local slim=""
	if grep -qs ODIN_TEST_SLIM "tests/core/$1"/*.odin; then
		slim="-define:ODIN_TEST_SLIM=true"
	fi
	if ! ./odin build "tests/core/$1" $FLAGS $slim -out:"$dir/test.efi"; then
		echo "  BUILD FAILED"
		return 1
	fi
	mformat -i "$dir/test.img" -C -T 131072 -v ODINTEST ::
	mcopy -i "$dir/test.img" "$dir/test.efi" "$TEMP/startup.nsh" ::/
	if [ -n "${UEFI_SHELL:-}" ]; then
		mmd -i "$dir/test.img" ::/EFI ::/EFI/BOOT
		mcopy -i "$dir/test.img" "$UEFI_SHELL" ::/EFI/BOOT/BOOTX64.EFI
	fi

	"$QEMU" -machine q35 -m 2048 $ACCEL -display none -monitor none -serial file:"$dir/test.log" -no-reboot -net none \
		-d cpu_reset,guest_errors -D "$dir/qemu.log" -pidfile "$dir/qemu.pid" \
		-device virtio-rng-pci \
		-drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
		-drive if=pflash,format=raw,file="$dir/vars.fd" \
		-drive if=virtio,format=raw,file="$dir/test.img" \
		-drive if=virtio,format=raw,snapshot=on,file="$TEMP/assets.img" \
		${UEFI_QEMU_FLAGS:-} &
	local qemu_pid=$!

	local result=TIMEOUT
	for _ in $(seq "$TIMEOUT"); do
		sleep 1
		if grep -q "ODIN_TEST_RESULT" "$dir/test.log" 2>/dev/null; then
			result=DONE
			break
		fi
		if grep -q "X64 Exception Type" "$dir/test.log" 2>/dev/null; then
			result=CRASH
			break
		fi
		if ! kill -0 "$qemu_pid" 2>/dev/null; then
			result=EXITED
			break
		fi
	done
	if [ "$result" = DONE ]; then
		for _ in 1 2 3; do
			kill -0 "$qemu_pid" 2>/dev/null || break
			sleep 1
		done
	fi
	kill "$qemu_pid" 2>/dev/null || true
	local status=0
	wait "$qemu_pid" 2>/dev/null || status=$?

	local line
	line="$(grep -a "ODIN_TEST_RESULT" "$dir/test.log" | tr -d '\r' || true)"
	if [ "$result" = EXITED ] && [ -n "$line" ]; then
		result=DONE
	fi
	if [ -n "$line" ]; then
		echo "$line in $((SECONDS - start)) s"
	fi
	if [ "$result" = DONE ]; then
		case "$line" in
			*" fail=0"*)
				if [ "$1" = sys/info ]; then cat "$dir/test.log"; echo; fi
				return 0;;
		esac
		result=FAIL
	fi
	echo "  $result (QEMU exit status $status)"
	cat "$dir/test.log"
	echo
	if [ -s "$dir/qemu.log" ]; then
		echo "QEMU log:"
		cat "$dir/qemu.log"
	fi
	return 1
}

if [ $# -gt 0 ]; then
	PACKAGES="$*"
fi
for package in $PACKAGES; do
	while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do
		sleep 1
	done
	dir="$TEMP/${package//\//_}"
	mkdir "$dir"
	(
		run_package "$package" "$dir" > "$dir/report" 2>&1 || echo "$package" > "$dir/failed"
		cat "$dir/report"
	) &
done
wait

FAILED="$(cat "$TEMP"/*/failed 2>/dev/null | tr '\n' ' ')"
if [ -n "$FAILED" ]; then
	echo "Failed: $FAILED"
	exit 1
fi
