# 0006. One release source, generated everywhere else

**Status:** Accepted. Implemented in 0.4.0.

## Decision

`release/releases.json` is the only file edited by hand to record a release. `scripts/release.py` validates it and generates or verifies the bundled in-app history, `CHANGELOG.md`, the Xcode marketing version and build number of the app target, and the version strings in the README. A pre-commit hook and the Swift tests run the same checks. See [release-management.md](../release-management.md).

## Reasons

- The brief forbids changing versions by hand in several unrelated places and requires automated detection of inconsistent versions and missing release notes.
- The in-app text is customer-facing and ships inside the app, so engineering notes live in the source but never reach the bundled file. Release text is checked for file names, paths, code formatting, web addresses and long hex strings.
- A release is "released" only with evidence: a date and a git tag or commit. An unreleased version is shown as such, so the app never claims a release that has not happened.

## Consequences

- The Xcode project file is edited by a script, which is why the check, not trust, guards it.
- 0.3.0 was built and tested but never tagged; it is listed as included in 0.4.0.
- There is no continuous integration yet, so the checks run before each commit through the hook (enabled once per clone) and in the test suite.
