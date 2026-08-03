# Contributing

Small tool, few rules.

## Please send the fix back

The licence (MPL-2.0) already requires that modifications to these files be
published under the same licence. A pull request is the easy way to satisfy
that, and it means the next person does not rediscover your bug. Even a one-line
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
- **The menu-bar app never cancels a job.** A waiter is something to look at.
  Breaking a run half-way through from a menu leaves a half-taken screenshot and
  no trace of why.

## Style

Bash: `set -euo pipefail`, and remember that `[ x ] && cmd` as a whole statement
exits the script when the test is false — use `if`. Swift: whatever
`swift build` accepts warning-free on the macOS in `Package.swift`.
