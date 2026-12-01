# Changelog

## Unreleased

### Added
- Opt-in cooperative interruption with a visible, current-layout pause key.
- Generation-scoped grants, menu readiness, registrar identity and latched stop requests.
- Standalone source packaging with an explicit payload, archive integrity checks,
  host-free regression tests and an isolated release build.

### Fixed
- Preserve an accepted human queue pause across cleanup and readiness expiry.
- Do not let stale callbacks or duplicate interruption undo an intentional Resume.
- Keep standalone test fixtures and documentation independent of consumer projects.

Existing non-cooperative capture/lease commands and the one-use idle approval
remain supported. Real hotkey delivery, menu visibility and native capture are
separate platform acceptance checks; host-free tests do not claim those results.

## v0.1.0

Initial screenshot/lease tooling. Subsequent changes before the next release
include capture-output validation and one-use idle-queue approval.
