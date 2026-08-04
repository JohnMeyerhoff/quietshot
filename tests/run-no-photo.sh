#!/bin/bash
# run-no-photo.sh — regression test: `quietshot run` must not exit 0 when no
# screenshot was actually written.
#
# screencapture's exit status is not trustworthy on macOS: it returns 0 even
# when it silently writes nothing — most commonly because the calling app
# never got Screen Recording permission, or because the window closed in the
# instant between being listed and being captured. Before the fix this test
# guards, `run` trusted that exit code and reported success (exit 0) anyway.
#
# A stub app that simply never shows a window would NOT reach that bug: `run`
# already `die`s (exit 1) when no window ever appears (see the poll loop in
# `bin/quietshot`). To reproduce the real gap, this test has to get `run` all
# the way to a "found the window, ran screencapture" state without ever
# putting a real window on screen. Two things are shadowed on PATH to do that:
#
#   - `swift` — the real window probe compiles and runs a CoreGraphics query.
#     The fake skips all of that and just echoes one synthetic
#     "windowID pid WxH" line, once the stub app below has announced its own
#     pid — so `windows_for` reports a "window" for a plain background script.
#   - `screencapture` — the fake exits 0 and writes nothing, reproducing the
#     exact silent failure this test exists for.
#
# GUI-free and fast (well under 10s): no real window is ever created, no real
# app is ever activated, and the screen lease is pointed at a private tmp dir
# (QUIETSHOT_LEASE_DIR) instead of the real /tmp/quietshot-lease — this test
# must not queue behind, or contend with, whatever else may hold the actual
# machine-wide screen lease right now. --idle 0 skips the quiet-keyboard gate,
# --resize "" skips the osascript resize step (there is no real GUI process to
# resize), --settle 0 skips the post-window pause, and --timeout keeps the
# window poll short in case of a future regression where no window is ever
# "seen" at all.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QUIETSHOT="$HERE/../bin/quietshot"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/quietshot-test.XXXXXX")"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

FAKEBIN="$TMP/fakebin"
LEASE_DIR="$TMP/lease"
mkdir -p "$FAKEBIN" "$LEASE_DIR"

# --- fake swift: reports a "window" for the stub the instant it has a pid ---
cat > "$FAKEBIN/swift" << 'FAKE_SWIFT'
#!/bin/bash
# Stand-in for the real `swift -` window probe: discard whatever program the
# caller piped in on stdin, and report one synthetic window once the stub app
# has announced its pid. Empty/missing pidfile == no window yet, same as a
# real app that has not shown one.
cat > /dev/null
if [ -s "${STUB_PIDFILE:?STUB_PIDFILE not set}" ]; then
    printf '999999 %s 100x100\n' "$(cat "$STUB_PIDFILE")"
fi
FAKE_SWIFT
chmod +x "$FAKEBIN/swift"

# --- fake screencapture: exits 0 and writes nothing — the exact silent
# failure real screencapture exhibits without Screen Recording permission ---
cat > "$FAKEBIN/screencapture" << 'FAKE_CAPTURE'
#!/bin/bash
exit 0
FAKE_CAPTURE
chmod +x "$FAKEBIN/screencapture"

# --- stub "app": never opens a window, just announces its own pid and waits
# around long enough for `run` to reach (and fail at) the capture step ---
STUB="$TMP/stub-app.sh"
cat > "$STUB" << 'STUB_APP'
#!/bin/bash
echo "$$" > "$STUB_PIDFILE"
sleep 5
STUB_APP
chmod +x "$STUB"

STUB_PIDFILE="$TMP/stub.pid"

CONF="$TMP/quietshot-apps.conf"
printf 'stubapp | StubApp | %s\n' "$STUB" > "$CONF"

OUT="$TMP/out.png"

set +e
STUB_PIDFILE="$STUB_PIDFILE" \
QUIETSHOT_APPS="$CONF" \
QUIETSHOT_LEASE_DIR="$LEASE_DIR" \
PATH="$FAKEBIN:$PATH" \
"$QUIETSHOT" run stubapp "$OUT" --resize "" --settle 0 --idle 0 --timeout 5
RC=$?
set -e

FAILED=0

if [ "$RC" -eq 0 ]; then
    echo "FAIL: run exited 0 with no screenshot written" >&2
    FAILED=1
else
    echo "ok: run exited non-zero (rc=$RC)"
fi

if [ -e "$OUT" ]; then
    echo "FAIL: $OUT was created despite the fake screencapture writing nothing" >&2
    FAILED=1
else
    echo "ok: no output PNG was created"
fi

if [ -d "$LEASE_DIR/screen" ]; then
    echo "FAIL: screen lease still held at $LEASE_DIR/screen after run failed" >&2
    FAILED=1
else
    echo "ok: screen lease released"
fi

if [ "$FAILED" -eq 1 ]; then
    echo "FAIL: run-no-photo" >&2
    exit 1
fi
echo "PASS: run-no-photo"
