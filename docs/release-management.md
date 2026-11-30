# Release management

How versions are numbered, where a release is recorded, and how every other place that shows a version is kept in step. Decision: [ADR 0006](adr/0006-release-management.md).

## Versioning policy

AiNanBan uses [semantic versioning](https://semver.org), `MAJOR.MINOR.PATCH`.

| Part | When it changes |
| --- | --- |
| MAJOR | An incompatible public contract or a compatibility-breaking release. Stays `0` during development |
| MINOR | Backward-compatible new functionality. While the major version is 0, a minor release may also change behaviour; that is listed under Compatibility Changes |
| PATCH | Backward-compatible fixes, maintenance and minor corrections |

A completed, documented milestone raises the version. The **build number** is a separate integer that only ever increases, one per version.

Some things are versioned independently of the app:

| Thing | Where its version lives | How it is checked |
| --- | --- | --- |
| Backend API contract | `info.version` in `docs/api/openapi.json` | Compared with `compatibility.apiContract` by `release.py check` |
| Call state machine specification | `specVersion` in `telephony/spec/call-state-machine.json` | Compared with `compatibility.telephonySpec` |
| Minimum iOS | `IPHONEOS_DEPLOYMENT_TARGET` in the Xcode project | Compared with `compatibility.minimumIOS` |
| Approved on-device model | Pinned Git commit in `ModelCatalog.swift`; shown in About and Local Intelligence | Catalog tests |
| Customer data files | Tolerant decoding today; no stored schema version yet (audit finding D2) | — |

## The single source

`release/releases.json` is the only file edited by hand to record a release. The newest entry is the current version. Each entry has:

| Field | Meaning |
| --- | --- |
| `version`, `build` | Semantic version and the build number |
| `status` | `released` or `unreleased` |
| `date`, `evidence` | Required when released: the date and a git tag or commit that proves it. Forbidden when unreleased |
| `includedIn` | For a version never released on its own (0.3.0): the later version that delivered it |
| `title`, `summary` | One short customer-facing title and sentence |
| `features`, `improvements`, `fixes`, `security`, `compatibility`, `limitations` | Customer-facing lists, shown as New Features, Improvements, Bug Fixes, Security Updates, Compatibility Changes and Known Limitations. Only non-empty lists appear |
| `engineering` | Technical notes. Written to `CHANGELOG.md` only; never bundled in the app |

Customer-facing text is checked for file names, paths, code formatting, web addresses, long hexadecimal strings and placeholder words, because it ships inside the app and must not expose internal paths, credentials, sensitive security findings or unpublished features. A release is never listed as shipped without evidence, and `limitations` is for honest gaps, not marketing.

## What is generated or verified from it

| File | Relationship |
| --- | --- |
| `AiNanBan/Resources/ReleaseHistory.json` | Generated: the customer-facing subset, bundled so the history works offline |
| `CHANGELOG.md` | Generated, with the engineering notes and a compatibility table |
| `AiNanBan.xcodeproj` | `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` of the app target are written from the newest entry. The test target keeps its own |
| `README.md` | The version badge and the pre-release sentence |
| The version shown in the app | Read at run time from the bundle's own metadata, never from a constant. A test compares it with the bundled history |

## Working with it

```bash
python3 scripts/release.py new 0.5.0        # add an entry for the next version (build number +1)
# edit release/releases.json: title, summary and the notes
python3 scripts/release.py sync             # normalise the source, rewrite every derived file
python3 scripts/release.py check            # verify; exit 1 and a list of problems if anything disagrees
python3 scripts/release.py release 0.5.0    # when it ships: status, date and tag name, then sync
python3 scripts/release.py check --tags     # optional: released entries must match real git tags or commits
```

Enable the commit gate once per clone:

```bash
git config core.hooksPath scripts/hooks
```

The hook runs `scripts/check_repo.py` before every commit: the release check, documentation links and anchors, a scan for exposed secrets, the script tests and the telephone gateway's tests (it fails, saying how to fix it, if the gateway's environment is missing). `check_repo.py --swift '<destination>'` also builds and tests the app, and `--tags` compares released versions with git tags. A built app is checked separately with `scripts/validate_build.py`. There is no continuous integration yet, so these and the Swift tests are the gates.

### Committing, tagging and pushing

`release.py commands` prints one command with every step joined by `&&`, so nothing after a failing step runs: the pre-flight checks, the commit (the hook may refuse it), the tag, `release.py check --tags` (the tag must be on the commit that sets the version) and only then the push.

```bash
python3 scripts/release.py release 0.5.0     # mark the entry released
python3 scripts/release.py commands --name 'Your Name' --email you@example.invalid --coauthor 'Name <address>'
```

The script prints the command and runs nothing. `scripts/test_handover.py` runs that exact command in throwaway repositories with a temporary bare remote and checks every failure: a failing pre-flight, a hook that blocks the commit, an existing tag, a tag on a commit whose project file shows another version, a missing remote, and a title containing shell metacharacters. In each, nothing after the failing step happened.

## What `check` verifies

- The source is valid: semantic versions, strictly descending order, build numbers that increase, a date and evidence for every released version, no date for an unreleased one, an unreleased version below a released one explained by `includedIn`, no unknown keys (a misspelled category would otherwise vanish), a title, a summary and at least one change for every version.
- Customer-facing text carries no internal detail.
- `CHANGELOG.md`, `ReleaseHistory.json` and the source's own formatting are exactly what `sync` would write.
- The Xcode app target and the README show the newest version and build.
- `compatibility` agrees with the Xcode deployment target, the specification and the API contract.
- With `--tags`, released entries match git: the tag or commit exists, **and its Xcode version is that version**. A tag made before the commit that sets the version points at the previous release's code, and this check reports it. Run `check --tags` after pushing.

`scripts/test_release.py` (39 tests, independent of the current version and release state) proves each check fails when it should, and `BundledReleaseHistoryTests` verifies the installed app against the bundled history.

## In the app

Settings → About AiNanBan shows the application name, installed version and build, the release date where one is recorded, the state and version of the on-device model, legal and licence information, the privacy policy status and support details. Under "What's New & Version History" releases appear newest first, the installed one open and the others closed, with Expand all and Collapse all. After an update a dismissible What's New sheet shows what changed since the version the owner last saw, once. A new customer sees no announcement, and a downgrade shows none.

If an in-app update check is ever added it must use the App Store's own mechanisms. The app does not download or run updated code.

## What counts as released

A version is released when its git tag exists and its entry says so. 0.1.0 is evidenced by commit `7f4f2d1` and 0.2.0 by tag `v0.2.0`. 0.3.0 was built and tested but never tagged, so it is listed as included in 0.4.0. 0.4.0 stays unreleased until `release.py release 0.4.0` is run and the tag is created.
