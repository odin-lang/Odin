#!/usr/bin/env bash
set -eu

ODIN_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
export ODIN_ROOT
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

"$ODIN_ROOT/odin" run "$ODIN_ROOT/misc/fixture-downloader" -o:speed -vet -vet-tabs -strict-style -vet-style -warnings-as-errors -disallow-do -out:"$OUT/fixture-downloader" -- tests "$@"
