# Contributing

Small tool, few rules.

## Please send the fix back

When distributing covered source or binaries, MPL-2.0 requires the corresponding
covered source to remain available under its terms. It does not require private
changes to be published or a contribution to be sent upstream. A pull request
is welcome and means the next person does not rediscover your bug. Even a one-line
"my app's window owner is not what I expected" note in the README's gotchas is
worth sending.

If you use quietshot in a product, a mention in your credits or licenses screen
is appreciated — not required beyond what the licence says.

## What a good PR looks like

- **One thing.** A flag, a gotcha, a bug.
- **Tested on a real app**, not just `bash -n`. Say which app shape you tried:
  a plain executable, a `.app` bundle, a sandboxed `.app`. They behave
  differently and that is where the bugs are.
- **Keep the comments.** This code is commented to explain *why* — the
  `pipefail`+`awk` SIGPIPE trap, the LaunchServices container, the second-copy
  window naming. Those comments are the value; a change that deletes one needs
  to explain why it is no longer true.

## Things that are deliberate, not oversights

- **`swift` for the window probe.** It costs ~1 s per probe and pulls in an
  Xcode toolchain. It is also the only way to read `CGWindowListCopyWindowInfo`
  without shipping a compiled binary in the repo. A precompiled helper would be
  faster and is a reasonable PR — with the source next to it.
- **No `kill` of anything we did not start.** A stale instance of the same app
  belongs to somebody else. If your PR wants to clean up, make it opt-in and
  loud.
- **The lease expires instead of tracking pids.** Every invocation is a fresh
  shell; a PID lock would mean nothing across them.
- **Legacy jobs are never canceled by the menu.** The explicit cooperative
  protocol is different: a visible, layout-verified umlaut hotkey latches a
  generation-scoped stop request. An admitted producer finishes any started
  key/chord pair, stops generating input, records interruption, closes only its
  owned fixture and restores the prior front application before releasing.
  Queue resume never resumes a partially applied run. No SIGSTOP, broad process
  killing or event-tap/keylogging implementation is acceptable.

## Cooperative interruption tests

Use `bash tests/interrupt-lease.sh` for isolated lease/subprocess tests and
`swift test --package-path menubar --scratch-path <owned-artifact-build>` for
injected registrar/layout tests. These tests must not register a real global
key, activate an app, inject input or change permissions. Queue tests inject
idle state rather than inspecting the live HID service. Keep builds away from
an already-running menu binary. Producer input plans must be closed and checked
before lease admission; do not replace proof with an unchecked declaration.
Set `TMPDIR` to an owned managed scratch directory and `QUIETSHOT_TEST_ROOT` to
an owned Swift-test directory explicitly; host shell and test-driver defaults
can differ. `bash tests/interrupt-fixture.sh no-photo` safely runs the older
capture regression with its remaining System Events route stubbed out.

Real keyboard delivery, visible menu-bar rendering, current-layout mapping and
native cleanup are separate manual acceptance gates, not claims made by mocks.
Never inject a bare umlaut into an unrelated editor to test the hotkey.

## Style

Bash: `set -euo pipefail`, and remember that `[ x ] && cmd` as a whole statement
exits the script when the test is false — use `if`. Swift: whatever
`swift build` accepts warning-free on the macOS in `Package.swift`.
