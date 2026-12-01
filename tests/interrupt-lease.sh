#!/bin/bash
# Host-free protocol tests. Never uses the live lease or HID input.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LEASE="$HERE/../bin/quietshot-lease"
TMP="$(mktemp -d "${TMPDIR:?}/quietshot-interrupt.XXXXXX")"
export QUIETSHOT_LEASE_DIR="$TMP/lease"
pid=""
foreign_pid=""
cleanup() {
    if [ -n "$pid" ]; then
        "$LEASE" interrupt --owner "${mode:-none}" --generation "${gen:-none}" || true
        wait "$pid" || true
    fi
    if [ -n "$foreign_pid" ]; then touch "$TMP/foreign/finish"; wait "$foreign_pid" || true; fi
    rm -rf "$TMP"
}
trap cleanup EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
field() { sed -n "s/^$1=//p" "$QUIETSHOT_LEASE_DIR/screen/meta" | tail -1; }
"$LEASE" reserve --owner test --idle 0 --interrupt-key ü --input-plan ascii-closed-v1
GEN="$(field generation)"
[ -n "$GEN" ] || fail 'missing invocation generation'
[ "$(field interrupt_key)" = ü ] || fail 'missing selected key'
"$LEASE" reserve --owner test --generation "$GEN" --ttl 90
"$LEASE" renew --owner test --generation "$GEN" --ttl 100
[ "$(field generation)" = "$GEN" ] || fail 'renewal changed generation'
[ "$(field input_plan)" = ascii-closed-v1 ] || fail 'renewal lost admission metadata'
if "$LEASE" release --owner test --generation stale; then fail 'stale generation released lease'; fi
[ "$(field generation)" = "$GEN" ] || fail 'stale release altered lease'
if "$LEASE" reserve --owner test --idle 0; then fail 'same owner adopted cooperative generation'; fi
"$LEASE" release --owner test --generation "$GEN"
"$LEASE" reserve --owner test --idle 0 --interrupt-key ü --input-plan ascii-closed-v1
[ "$(field generation)" != "$GEN" ] || fail 'same owner reused generation'
"$LEASE" release --owner test --generation "$(field generation)"
echo 'PASS: invocation generations fence renewal/release and preserve metadata'

"$LEASE" reserve --owner duplicate --idle 0 --interrupt-key ü --input-plan ascii-closed-v1
duplicate_gen="$(field generation)"
"$LEASE" interrupt --owner duplicate --generation "$duplicate_gen"
"$LEASE" resume
"$LEASE" interrupt --owner duplicate --generation "$duplicate_gen"
[ ! -f "$QUIETSHOT_LEASE_DIR/paused" ] || fail 'duplicate interrupt undid deliberate Resume'
set +e
"$LEASE" check --owner duplicate --generation "$duplicate_gen"
duplicate_rc=$?
set -e
[ "$duplicate_rc" -eq 130 ] || fail 'Resume revived canceled original run'
"$LEASE" release --owner duplicate --generation "$duplicate_gen"
echo 'PASS: duplicate interrupt preserves deliberate Resume and original cancellation'
set +e
"$LEASE" with --owner no-menu --idle 0 --interrupt-key ü --input-plan ascii-closed-v1 --ready-wait 1 -- touch "$TMP/forbidden"
rc=$?
set -e
[ "$rc" -eq 75 ] || fail "missing ready must return 75, got $rc"
[ ! -e "$TMP/forbidden" ] || fail 'ran without readiness'
[ ! -d "$QUIETSHOT_LEASE_DIR/screen" ] || fail 'timeout leaked lease'
echo 'PASS: missing menu readiness prevents dispatch and cleans lease'

wait_file() {
    local n
    for n in {1..100}; do [ ! -f "$1" ] || return 0; sleep 0.05; done
    fail "file never appeared: $1"
}
ready() {
    printf 'owner=%s\ngeneration=%s\nkey=ü\nregistrar=%s\nexpires=%s\n' "$1" "$2" "$3" "$4" > "$QUIETSHOT_LEASE_DIR/screen/ready.new"
    mv "$QUIETSHOT_LEASE_DIR/screen/ready.new" "$QUIETSHOT_LEASE_DIR/screen/ready"
}
for mode in hotkey term loss restart; do
    mkdir -p "$TMP/$mode"
    "$LEASE" with --owner "$mode" --idle 0 --ttl 9 --interrupt-key ü --input-plan ascii-closed-v1 --ready-wait 5 -- bash "$HERE/interrupt-fixture.sh" child "$TMP/$mode" >"$TMP/$mode.log" 2>&1 &
    pid=$!
    wait_file "$QUIETSHOT_LEASE_DIR/screen/meta"
    gen="$(field generation)"
    # Neither a stale generation nor expired ready may dispatch the child.
    ready "$mode" old menu "$(( $(date +%s) + 3 ))"
    sleep 0.15
    [ ! -f "$TMP/$mode/started" ] || fail 'stale ready dispatched child'
    ready "$mode" "$gen" menu 1
    sleep 0.15
    [ ! -f "$TMP/$mode/started" ] || fail 'expired ready dispatched child'
    ready "$mode" "$gen" menu "$(( $(date +%s) + 3 ))"
    wait_file "$TMP/$mode/started"
    if "$LEASE" interrupt --owner "$mode" --generation stale; then fail 'stale hotkey accepted'; fi
    [ ! -f "$QUIETSHOT_LEASE_DIR/paused" ] || fail 'stale callback paused queue'
    case "$mode" in
        hotkey)
            "$LEASE" interrupt --owner "$mode" --generation "$gen"
            "$LEASE" interrupt --owner "$mode" --generation "$gen"
            "$LEASE" renew --owner "$mode" --generation "$gen" --ttl 10
            set +e
            "$LEASE" check --owner "$mode" --generation "$gen"
            check_rc=$?
            set -e
            [ "$check_rc" -eq 130 ] || fail 'renewal revived interrupted job'
            expected=130 ;;
        term) kill -TERM "$pid"; expected=130 ;;
        loss) rm "$QUIETSHOT_LEASE_DIR/screen/ready"; expected=75 ;;
        restart) ready "$mode" "$gen" replacement "$(( $(date +%s) + 3 ))"; expected=75 ;;
    esac
    set +e
    wait "$pid"; rc=$?
    pid=""
    set -e
    [ "$rc" -eq "$expected" ] || fail "$mode outcome $rc, expected $expected"
    [ -f "$TMP/$mode/cleaned" ] || fail "$mode did not complete owned cleanup"
    [ ! -d "$QUIETSHOT_LEASE_DIR/screen" ] || fail "$mode leaked lease"
    if [ "$mode" = hotkey ] || [ "$mode" = term ]; then
        [ -f "$QUIETSHOT_LEASE_DIR/paused" ] || fail 'human stop did not latch queue pause'
        "$LEASE" resume
    fi
    echo "PASS: $mode stops cooperatively, waits for cleanup and releases exact lease"
done

# Run an actual independent heartbeat while another owned invocation stops.
mkdir -p "$TMP/foreign"
QUIETSHOT_LEASE_DIR="$TMP/foreign-lease" "$LEASE" with --owner foreign --ttl 3 --idle 0 -- bash "$HERE/interrupt-fixture.sh" hold "$TMP/foreign" > "$TMP/foreign.log" 2>&1 &
foreign_pid=$!
wait_file "$TMP/foreign/started"
foreign_expiry="$(sed -n 's/^expires=//p' "$TMP/foreign-lease/screen/meta")"
"$LEASE" with --owner timed-out --idle 0 --interrupt-key ü --input-plan ascii-closed-v1 --ready-wait 3 -- touch "$TMP/never" > "$TMP/timeout.log" 2>&1 &
pid=$!
set +e
wait "$pid"; rc=$?
pid=""
set -e
[ "$rc" -eq 75 ] || fail 'owned timeout changed'
[ "$(sed -n 's/^expires=//p' "$TMP/foreign-lease/screen/meta")" -gt "$foreign_expiry" ] || fail 'foreign heartbeat stopped'
[ ! -e "$TMP/foreign/finish" ] || fail 'foreign child touched'
touch "$TMP/foreign/finish"
wait "$foreign_pid"
foreign_pid=""
[ ! -d "$TMP/foreign-lease/screen" ] || fail 'foreign normal completion leaked'
echo 'PASS: independent active child and renewing heartbeat survive owned timeout'

# A foreign heartbeat stop file and lease generation are not touched by a stale
# release or renew, including the same-owner ABA case.
"$LEASE" reserve --owner same --idle 0 --interrupt-key ü --input-plan ascii-closed-v1
old="$(field generation)"
"$LEASE" release --owner same --generation "$old"
"$LEASE" reserve --owner same --idle 0 --interrupt-key ü --input-plan ascii-closed-v1
new="$(field generation)"
printf 'foreign\n' > "$QUIETSHOT_LEASE_DIR/heartbeat-stop-foreign"
if "$LEASE" renew --owner same --generation "$old"; then fail 'stale renewal accepted'; fi
if "$LEASE" release --owner same --generation "$old"; then fail 'stale release accepted'; fi
[ "$(field generation)" = "$new" ] || fail 'replacement modified'
[ -f "$QUIETSHOT_LEASE_DIR/heartbeat-stop-foreign" ] || fail 'foreign heartbeat touched'
"$LEASE" release --owner same --generation "$new"
echo 'PASS: same-owner ABA and foreign heartbeat preservation'

set +e
"$LEASE" with --owner legacy --idle 0 -- bash "$HERE/interrupt-fixture.sh" exit-seven
rc=$?
set -e
[ "$rc" -eq 7 ] || fail 'legacy exit was not preserved'
[ ! -d "$QUIETSHOT_LEASE_DIR/screen" ] || fail 'legacy failure leaked lease'
echo 'PASS: legacy command exit preserved'

"$LEASE" pause
"$LEASE" with --owner queued-term --idle 0 --wait 2 -- touch "$TMP/queued-forbidden" > "$TMP/queued-term.log" 2>&1 &
pid=$!
wait_file "$QUIETSHOT_LEASE_DIR/waiters/queued-term"
kill -TERM "$pid"
set +e
wait "$pid"; rc=$?
pid=""
set -e
[ "$rc" -eq 143 ] || fail "TERM while acquiring did not terminate wrapper: $rc"
[ ! -e "$TMP/queued-forbidden" ] || fail 'interrupted waiter dispatched'
[ ! -e "$QUIETSHOT_LEASE_DIR/waiters/queued-term" ] || fail 'interrupted waiter leaked announcement'
"$LEASE" resume
echo 'PASS: interrupted acquisition removes waiter and does not dispatch'

"$LEASE" reserve --owner legacy-short --ttl 1 --idle 0
"$LEASE" release --owner legacy-short
echo 'PASS: legacy short TTL remains accepted'
