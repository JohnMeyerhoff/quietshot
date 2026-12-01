#!/bin/bash
# Standalone host-free checks; never touch the live queue or launch the menu app.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[ "$#" -eq 1 ] && [[ "$1" = /* ]] || { echo 'usage: bash tests/check.sh NEW_ABSOLUTE_OUTPUT' >&2; exit 2; }
umask 077
mkdir "$1"
OUT="$(cd "$1" && pwd)"
mkdir "$OUT/tmp" "$OUT/test-state"
export TMPDIR="$OUT/tmp/" QUIETSHOT_TEST_ROOT="$OUT/test-state"
run() {
    local name="$1"; shift
    if "$@" > "$OUT/$name.log" 2>&1; then
        printf 'PASS: %s\n' "$name"
    else
        local rc=$?
        printf 'FAIL: %s (exit %s); see %s/%s.log\n' "$name" "$rc" "$OUT" "$name" >&2
        return "$rc"
    fi
}
syntax() {
    local file
    for file in "$ROOT/bin/quietshot" "$ROOT/bin/quietshot-lease" "$ROOT"/tests/*.sh; do
        bash -n "$file" || return "$?"
    done
}
run syntax syntax
run package-controls python3 -B "$ROOT/tools/test_release.py"
run capture-no-output bash "$ROOT/tests/interrupt-fixture.sh" no-photo
run expedite bash "$ROOT/tests/expedite-lease.sh"
run interruption bash "$ROOT/tests/interrupt-lease.sh"
run swift-tests swift test --package-path "$ROOT/menubar" --scratch-path "$OUT/test-build"
run release-build swift build --configuration release --package-path "$ROOT/menubar" --scratch-path "$OUT/release-build"
printf 'PASS: standalone source checks; no GUI or global hotkey was exercised\n'
