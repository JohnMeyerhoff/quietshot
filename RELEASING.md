# Preparing a release

Use macOS 14 or later, the Xcode toolchain and Python 3.9 or later. No package
installation, application launch, global key registration or privacy-permission
change is performed by these checks.

From this repository (or an extracted source package):

```sh
python3 -B tools/release.py --output /absolute/path/to/new-candidate
```

The output must be new and outside the source tree. The tool:

1. Requires every Git-visible candidate file to match `release-files.txt`.
2. Rejects path escapes, links, private home paths and private-key markers.
3. Builds a deterministic `quietshot-next-source.zip` with preserved executable modes.
4. Reopens it, checks exact membership/bytes/modes and extracts into a fresh tree.
5. Runs `tests/check.sh` **from that extracted tree**, including isolated lease,
   capture-failure, packaging, Swift regression and release-compilation checks.
6. Writes `release-report.json` with source and archive hashes and actual results.

Logs and compiled test/menu products remain beside the package, never inside it.
The ZIP is a source candidate, not an installed, signed or notarized application.
The `Unreleased` changelog deliberately does not pretend a version was published.

Before publishing, review the candidate diff and archive contents, reconcile the
changelog with the selected version, and perform any required native acceptance
on the intended macOS/keyboard layout. Commit/tag/push and creating a hosted
release are explicit maintainer actions; this packager does none of them.

## Boundary rules

Keep project-specific adapters, internal review records, machine app rosters and
consumer archive helpers in their owning projects. The public tests must work
without a parent checkout. New public files must be deliberately added to the
payload manifest; caches, private configs and local builds must stay excluded.
Do not weaken the manifest or scan to make an unexpected file disappear.

For checks without packaging:

```sh
bash tests/check.sh /absolute/path/to/new-check-output
```
