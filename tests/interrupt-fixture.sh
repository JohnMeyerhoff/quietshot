#!/bin/bash
# Benign cooperative child: files only, no GUI, HID, activation or signals.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LEASE="$HERE/../bin/quietshot-lease"
case "${1:-}" in
    crossing)
        : "${QUIETSHOT_LEASE_DIR:?isolated test lease required}"
        exec "$LEASE" with --owner crossing --idle 0 --ttl 30 --interrupt-key ü \
            --input-plan ascii-closed-v1 --ready-wait 5 -- /bin/bash "$0" "$2" "$3"
        ;;
    no-photo)
        # The old regression shadows Swift/capture but not osascript. Close that
        # remaining live System Events path without editing its historical test.
        tmp="$(mktemp -d "${TMPDIR:?}/quietshot-no-photo-isolated.XXXXXX")"
        trap 'rm -rf "$tmp"' EXIT
        mkdir "$tmp/work"
        ln -s /usr/bin/true "$tmp/osascript"
        PATH="$tmp:$PATH" TMPDIR="$tmp/work/" bash "$HERE/run-no-photo.sh"
        ;;

    exit-seven) exit 7 ;;
    hold)
        out="$2"
        touch "$out/started"
        for ((i=0; i<300; i++)); do
            [ ! -f "$out/finish" ] || exit 0
            sleep 0.1
        done
        exit 93 ;;
    child)
        out="$2"
        : "${QUIETSHOT_LEASE_DIR:?isolated test lease required}"
        : "${QUIETSHOT_GENERATION:?}" "${QUIETSHOT_OWNER:?}" "${QUIETSHOT_REGISTRAR:?}"
        touch "$out/started"
        for ((i=0; i<100; i++)); do
            if "$LEASE" check --owner "$QUIETSHOT_OWNER" --generation "$QUIETSHOT_GENERATION"; then
                sleep 0.05
            else
                rc=$?
                # Model owned cleanup; the lease must remain held throughout.
                sleep 0.2
                [ -f "$QUIETSHOT_LEASE_DIR/screen/meta" ] || exit 91
                touch "$out/cleaned"
                exit "$rc"
            fi
        done
        exit 92 ;;
    *) printf 'Expected crossing, no-photo, exit-seven, hold or child\n' >&2; exit 2 ;;
esac
