#!/bin/bash
# A human may waive idle for one waiting job without waiving the screen slot.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LEASE="$HERE/../bin/quietshot-lease"
TMP="$(mktemp -d "${TMPDIR:?}/quietshot-expedite.XXXXXX")"
cleanup() {
    for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; done
    rm -rf "$TMP"
}
pids=()
trap cleanup EXIT
mkdir -p "$TMP/bin" "$TMP/lease"
printf '#!/bin/bash\nprintf '\''"HIDIdleTime" = 0\\n'\''\n' > "$TMP/bin/ioreg"
chmod +x "$TMP/bin/ioreg"
export QUIETSHOT_LEASE_DIR="$TMP/lease" PATH="$TMP/bin:$PATH"

wait_for_waiter() {
    local owner="$1" n
    for n in {1..50}; do
        [ -f "$TMP/lease/waiters/$owner" ] && return 0
        sleep 0.1
    done
    echo "waiter $owner never appeared" >&2; exit 1
}

"$LEASE" with --owner invited --idle 30 --wait 8 -- touch "$TMP/invited" &
pids+=("$!")
wait_for_waiter invited
# The menu writes a one-use approval tied to the live waiter token.
token="$(sed -n 's/^token=//p' "$TMP/lease/waiters/invited")"
[ -n "$token" ] || { echo 'missing waiter token' >&2; exit 1; }
mkdir -p "$TMP/lease/expedite"
printf 'token=%s\nexpires=%s\n' "$token" "$(( $(date +%s) + 30 ))" > "$TMP/lease/expedite/invited"
wait "${pids[0]}"
[ -f "$TMP/invited" ] || { echo 'invited job did not run' >&2; exit 1; }
[ ! -e "$TMP/lease/expedite/invited" ] || { echo 'approval was not consumed' >&2; exit 1; }
echo 'PASS: a named waiting job can bypass idle once'

# An approval must never bypass pause, even if it was granted before pausing.
"$LEASE" pause >/dev/null
"$LEASE" reserve --owner paused-job --idle 30 --wait 3 >"$TMP/paused.log" 2>&1 &
pids+=("$!")
wait_for_waiter paused-job
printf 'token=%s\nexpires=%s\n' "$(sed -n 's/^token=//p' "$TMP/lease/waiters/paused-job")" "$(( $(date +%s) + 30 ))" > "$TMP/lease/expedite/paused-job"
sleep 1.2
[ ! -d "$TMP/lease/screen" ] || { echo 'paused queue granted screen' >&2; exit 1; }
"$LEASE" resume >/dev/null
wait "${pids[1]}"
"$LEASE" release --owner paused-job >/dev/null
echo 'PASS: pause blocks approved waiter until resume'

# An already-held screen is never bypassed; an approval remains tied to this waiter.
"$LEASE" reserve --owner holder --idle 0 >/dev/null
"$LEASE" reserve --owner queued --idle 30 --wait 6 >"$TMP/queued.log" 2>&1 &
pids+=("$!")
wait_for_waiter queued
printf 'token=%s\nexpires=%s\n' "$(sed -n 's/^token=//p' "$TMP/lease/waiters/queued")" "$(( $(date +%s) + 30 ))" > "$TMP/lease/expedite/queued"
sleep 1.2
[ "$(sed -n 's/^owner=//p' "$TMP/lease/screen/meta")" = holder ] || { echo 'approved waiter stole held screen' >&2; exit 1; }
"$LEASE" release --owner holder >/dev/null
wait "${pids[2]}"
[ ! -e "$TMP/lease/expedite/queued" ] || { echo 'queued approval was not consumed' >&2; exit 1; }
"$LEASE" release --owner queued >/dev/null
echo 'PASS: held screen remains exclusive'

# Neither a past invocation nor an expired approval can authorize a new one.
for kind in stale expired; do
    "$LEASE" reserve --owner "$kind" --idle 30 --wait 3 >"$TMP/$kind.log" 2>&1 &
    pid=$!; pids+=("$pid")
    wait_for_waiter "$kind"
    token="$(sed -n 's/^token=//p' "$TMP/lease/waiters/$kind")"
    if [ "$kind" = stale ]; then token="old-token"; expiry="$(( $(date +%s) + 30 ))";
    else expiry="$(( $(date +%s) - 1 ))"; fi
    printf 'token=%s\nexpires=%s\n' "$token" "$expiry" > "$TMP/lease/expedite/$kind"
    if wait "$pid"; then echo "$kind approval granted screen" >&2; exit 1; fi
    [ ! -d "$TMP/lease/screen" ] || { echo "$kind approval granted screen" >&2; exit 1; }
done
echo 'PASS: stale and expired approvals cannot grant a new waiter'
