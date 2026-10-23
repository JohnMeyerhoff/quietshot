# quietshot

Screenshot Mac app windows **without stealing focus**, and only when the
machine is quiet.

```bash
quietshot run myapp shots/settings.png --screen settings
```

That launches the app, waits for *its* window to actually exist, resizes it,
captures it, and quits it again — while whatever you were typing in keeps the
keyboard.

## The problem it solves

Everyone writes this once:

```bash
(MyApp --screen settings >/tmp/run.log 2>&1 &) ; sleep 6 ; screencapture -l $(…) out.png
```

and then lives with it:

- **the `sleep` is a guess** — too short and you photograph an empty window,
  too long and every screen costs six idle seconds;
- **the app jumps in front of you** mid-sentence, and stays there;
- **it leaks** — the app is still running an hour later;
- **two of them at once** fight over the screen, and each blames flaky tooling;
- and it is a shape **no permission system can allowlist**: a subshell, a
  background job and a second command can never match one rule. (That last one
  is why this exists. If a coding agent takes your screenshots, every run was a
  prompt.)

quietshot polls for the window instead of sleeping, hands focus back the moment
the window exists, quits what it started, and queues behind a one-slot lease so
two runs take turns.

## Install

```bash
git clone https://github.com/JohnMeyerhoff/quietshot.git
export PATH="$PWD/quietshot/bin:$PATH"
```

No build step and no dependencies: `bin/quietshot` and `bin/quietshot-lease`
are bash scripts. You need macOS and an Xcode toolchain, because the window
probe is an inline `swift` script.

### Two permissions, and a restart

quietshot uses `screencapture` to photograph a window and `osascript`
(System Events) to resize one and to hand focus back afterwards. Both are behind
macOS privacy gates, and **the grant belongs to whatever app runs your shell** —
Terminal, iTerm, VS Code, your agent's host app — not to quietshot:

| What you run | Needs | Where |
|---|---|---|
| `quietshot apps`, `owners`, `list` | nothing | — |
| `quietshot capture` / `run` | **Screen Recording** | System Settings → Privacy & Security → Screen Recording |
| `--resize`, and focus being handed back | **Accessibility** | System Settings → Privacy & Security → Accessibility |

`owners` and `list` work with no grant at all, because they read only window
owner names, pids and bounds — never window *titles*, which are the part Screen
Recording protects. Use them to check your config before granting anything. (If
`owners` comes back empty on your macOS version, grant Screen Recording and
relaunch anyway — the gate has moved before.)

**Screen Recording only takes effect after you quit and reopen that app.** Until
you do, captures keep failing (or come out as a desktop picture) no matter how
many times you approve the dialog. Accessibility usually applies immediately;
relaunch if it does not.

An agent cannot click these dialogs for you. If one is driving the install, it
should stop and tell you exactly which app to grant, then wait for you to
restart it.

### Let an agent do the setup

Paste this into Claude Code, Codex, or any competent coding agent, in the
project you want screenshots of:

```text
Set up quietshot (https://github.com/JohnMeyerhoff/quietshot) for this project.

1. Clone it somewhere durable (~/tools/quietshot), or add it as a git submodule
   at vendor/quietshot. Do not copy the scripts into this repo.
2. Create quietshot-apps.conf at this repo's root, based on
   quietshot-apps.conf.example. One line per app:
       <name> | <window owner> | <launch target>
   The window owner is what the *window* is called, which is often NOT the
   target or executable name. Get it by running `quietshot owners` while the app
   is on screen and copying what you see — do not guess it. The launch target is
   an executable or a .app bundle; globs are allowed and the newest match wins,
   so a DerivedData path can stay unpinned. Use `-` for apps I start myself.
3. Verify the config with `quietshot apps` and `quietshot owners`. These need no
   macOS permissions, so they must work before we go further.
4. Now try `quietshot capture <name> /tmp/qs-test.png`. This is where macOS
   privacy gates bite:
     - screenshots need Screen Recording,
     - --resize and focus restoration need Accessibility (it drives System
       Events via osascript),
     - and the grant applies to the app running your shell, not to quietshot.
   You cannot click those dialogs. When you hit one, STOP and tell me: which
   app I must grant, which permission, and that I have to quit and reopen that
   app afterwards — Screen Recording does not take effect until I do.
5. After I confirm the grant and the restart, verify end to end:
       quietshot run <name> /tmp/qs-run.png
   and show me the PNG. Then run `quietshot-lease status` and explain what it
   reports.
6. Finally, tell me the one command I would use for my own screenshots, using my
   real app name and a sensible output path.

Rules while you do this:
- Never kill or resize an app instance you did not start.
- --idle 0 exists for CI. Do not put it in my normal workflow: the idle wait is
  the feature — it is what stops a window appearing while I am typing.
- If a run says "machine never went idle", that is correct behaviour, not a bug.
```

## Configure

Copy `quietshot-apps.conf.example` to `quietshot-apps.conf` in your project and
add a line per app:

```
myapp    | MyApp    | .build/debug/MyApp
mymacapp | MyMacApp | ~/Library/Developer/Xcode/DerivedData/MyMacApp-*/Build/Products/Debug/MyMacApp.app
```

The middle field is what the **window** is called, which is often not what the
target is called. `quietshot owners` prints every on-screen window owner — copy
what you see rather than guessing. Paths may be globs; the newest match wins, so
you can point at a DerivedData build without hardcoding its hash.

The config is found via `$QUIETSHOT_APPS`, then `./quietshot-apps.conf`, then
the same file at your git repo root.

## Use

```bash
quietshot apps                              # what is configured
quietshot owners                            # every on-screen window owner
quietshot list myapp                        # "windowID pid WxH" per window

quietshot run myapp out.png --screen settings          # launch → shoot → quit
quietshot run myapp out.png --settle 8 -- --seed 42    # your own launch args
quietshot run myapp out.png --keep                     # leave it up, print pid

quietshot capture myapp out.png             # attach to a running instance
quietshot capture myapp out.png --pid 1234  # …a specific one
```

In CI, or on a machine with nobody at it, add `--idle 0` so it never waits for a
human.

## How it stays out of your way

- **Capturing needs no focus and no raise.** `screencapture -l <windowID>` reads
  that window's own buffer, so an occluded background window comes out right —
  inactive title-bar chrome is the only tell. Nothing is ever raised to be
  photographed.
- **The launch hands focus straight back.** A plain executable activates itself
  on launch; quietshot remembers who was frontmost and restores it as soon as
  the window appears, before the settle and the capture. `.app` bundles go
  through `open -g` and never activate at all.
- **It waits for a quiet keyboard** — 5 s of no keystroke and no mouse by
  default (`--idle`), because a window appearing while you type is the whole
  annoyance. `--front`, which keeps the app frontmost for the capture, asks for
  30 s.
- **It only ever signals what it started.** A pre-existing instance of the same
  app is never resized, never quit, never touched beyond being read out of the
  window list.
- **It writes nothing but the PNG and a log.**

## The screen lease

A machine has many CPUs and one display: one keyboard focus, one frontmost app,
one human. `quietshot-lease` is a single-slot lease for it, in the shape of a
device lease (reserve / release / expire / heartbeat):

```bash
quietshot-lease with --owner ci --idle 30 -- ./take-all-screenshots.sh
quietshot-lease status        # who holds it, who is waiting, how idle you are
quietshot-lease pause         # not now — nothing takes the screen
quietshot-lease resume
```

`run` takes it automatically. Reach for it directly around anything else that
raises, resizes, activates or types — leases expire, so a crashed job cannot
hold the screen forever.

Blocked waiters announce themselves, which is what makes the queue visible:

```
$ quietshot-lease waiters
ci-shots     screenshot sweep    5   42   idle
docs-build   render figures      0   17   held by ci-shots
```

## The menu-bar indicator (optional)

```bash
swift run --package-path menubar
```

A ⌛ with a number: how many jobs are waiting for you to stop typing. Click it
for who they are and what they want — and for the **pause** switch, which is the
"not now, I'm using this machine" button. ⏸ means nothing will take the screen
until you resume. For an idle-blocked job, **Process in 1 second (ignore idle)**
approves only that live waiter once; it does not bypass pause or a held screen.
The waiter polls about once per second and the approval expires after 30 seconds.

The menu writes only human decisions (pause and a per-waiter approval); the
lease script stays the authority on granting the screen slot. Without the
indicator, the idle gate and lease still work normally.

## Gotchas it already knows about

- **"MyApp 2" is also MyApp.** macOS numbers the owner name of a second live
  copy, so an exact-name match goes blind exactly when a stale instance is
  running. Both are matched.
- **Sandboxed apps must be launched by LaunchServices.** Exec'ing
  `MyApp.app/Contents/MacOS/MyApp` gets no container and silently never shows a
  window — no error, no log. Bundles go through `open -g -n`, and the pid is
  found by diffing the process list.
- **The window owner is not the target name.** `quietshot owners`.

## Contributing

PRs welcome — see [CONTRIBUTING.md](CONTRIBUTING.md). If quietshot is useful to
you, a line in your project's credits or licenses screen is appreciated (and for
modified copies of these files, the MPL asks for it).

## License

[MPL-2.0](LICENSE). Use it commercially, mix it into closed-source products; if
you modify these files, publish those modifications under the same license.
