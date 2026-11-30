# Testing

How to run every test, what each suite proves, what has been run on a physical device, and what is **unverified**. Results below are from 2026-11-29 on the iPhone 17 simulator (iOS 27.2) and Python 3.15, at version 0.4.0.

## Automated tests

### Swift (152 tests)

```bash
xcodebuild test -project AiNanBan.xcodeproj -scheme AiNanBan -destination 'platform=iOS Simulator,name=iPhone 17'
```

They run on the simulator with a fake inference engine and a stub URL protocol: no GPU, model or network is needed. The app must be signed (Xcode's default "Sign to Run Locally" is enough); an unsigned build cannot reach the Keychain and ten account tests fail with `-34018`, which is a property of the run and not of the app.

| Area | What is checked |
| --- | --- |
| Model catalog and selection | Catalog invariants, device selection, safe file names |
| Download and storage | Resumable download, retries, redirects, HTTPS only, hash mismatch deleted, repair, restart recovery, backup exclusion |
| Install state machine | Confirmation, Wi-Fi gate, loading, test inference, failure with stage and code |
| Chat | Streaming, Stop keeps the text, answering again after a stop, the real reason when the model is not ready, retrieval of only relevant memory, tool-request validation |
| Security | Attempt limiting and lockout, the lock surviving a restart, password change, re-lock rules, unreadable files set aside and never overwritten |
| Settings | Every setting's logic and saved format, tolerant decoding of older files, data export (never credentials), notification scheduling, support requests, the profile picture, bundled licences |
| Responsiveness | A stuck speech service cannot freeze the screen |
| Release history (27 tests) | The bundled history decodes; its newest entry equals the installed version and build; versions and builds descend; every release has notes; customer text carries no internal detail; no engineering notes in the bundle; unreadable data, a missing resource and an unknown schema fail with their reason; every What's New rule (new customer, update, downgrade, unreadable versions, never a newer version, never twice) |

### Python, standard library only (72 tests)

```bash
python3 scripts/release.py check                       # the release gate
python3 -m unittest discover -s scripts -v             # 39 tests of the release checks and the tag check
python3 -m unittest discover -s telephony/gateway -v   # 33 tests of the call state machine and contract
```

| Suite | What is checked |
| --- | --- |
| `scripts/test_release.py` | The real repository is consistent; a wrong marketing version, build, README, hand-edited changelog or stale bundled history is detected; missing release notes, a misspelled category, internal detail in customer text, out-of-order versions, a build that does not increase, a released version without date or evidence, and a compatibility mismatch are each detected; `sync` repairs everything; engineering notes never reach the bundle; the tests do not depend on the current version or whether it is released. A throwaway git repository checks `--tags`: a tag created before the commit that sets the version, a missing tag, a wrong commit and a tag on an unreleased entry are each reported |
| `telephony/gateway/test_call_machine.py` | The specification is well formed (every state reachable and able to finish, terminal states have no way out); 17 scripted calls end where they should; duplicate, late and reordered events change nothing; a confirmed transfer answer beats a safety timer; a third transfer is refused; terminal states absorb everything; and, over 300 random seeds per scenario, duplicated, delayed and dropped events never violate the invariants |
| `telephony/gateway/test_contract.py` | The OpenAPI document's references resolve, operations are unique and documented, provider endpoints use the signature and customer endpoints the token, mutating requests carry an idempotency key, no real host is baked in, and the state lists equal the specification |

The randomized tests were checked by mutation: planting two violations in a copy of the specification (an internal event that completes a call, one that bridges it) made hundreds of generated streams fail.

All telephone tests use **simulated** events. They show the logic is consistent, not that a provider behaves this way.

### Results, 2026-11-29

| Run | Result |
| --- | --- |
| Swift, full suite, iPhone 17 simulator | 152 of 152 pass. Run twice: once on a copy of the project with a stub in place of the MLX engine, once on the real project with the MLX packages linked |
| Python, release scripts | 39 of 39 pass, also in four release states: 0.4.0 unreleased, 0.4.0 released, a new 0.5.0 unreleased, 0.5.0 released |
| Python, telephone logic and contract | 33 of 33 pass |
| `release.py check` | Passes: 0.4.0 (build 4), 4 releases, every derived file matches the source |

An earlier run of the real project that was built unsigned reported 142 passing and 10 failing; all ten were the Keychain entitlement error above, and the same suites passed once the build was signed.

## Build verification

The whole project, including the real MLX engine and every MLX package, builds for a generic iOS device with no errors and produces `default.metallib` (4.7 MB). This is a build result. It says nothing about whether the model loads or answers.

## Integration tests

None exist. There is no backend, provider or hosted model to integrate with. Milestone B adds tests that replay payloads recorded from real calls.

## Regression tests

Every defect found so far has a test that fails without the fix: the Settings freeze (`UnblockedTests`, `VoiceCatalogTests`), the chat stuck on "replying" after an error, data loss from an unreadable file (`PersistedValueSafetyTests`), and the 0.4.0 What's New rules. The pre-commit hook runs the release and telephone suites before every commit.

## Security tests

Unit-level only: attempt limiting, re-lock, password change, unreadable-file safety, download integrity and HTTPS-only redirects, file names that escape the model folder, export without credentials, and the telephone invariants (simulated). No penetration test, no VoiceOver audit and no review by an independent party has been done (audit findings S1, U2).

## Physical-device test matrix

A paired iPhone 17 exists; nothing has been run on it because the build needs the owner's signing team.

| Check | Result |
| --- | --- |
| Model install over Wi-Fi: download, verify, load, test inference | Not run |
| First answer: time to first words, tokens per second | Not run |
| Stop mid-answer, then ask again | Not run |
| Airplane Mode: answer with no network | Not run |
| Kill the app mid-download, relaunch: resumes from saved bytes | Not run |
| Memory use after load and after ten minutes | Not run |
| Battery and thermal state over ten minutes | Not run |
| Memory warning: model unloads, next message reloads | Not run |
| Face ID, re-lock, privacy shield in the app switcher | Not run |
| About screen and What's New on a device, VoiceOver, Dynamic Type | Not run |
| Telephone conditions (locked, backgrounded, terminated, force-quit, network loss) | Not run. See [telephony.md](telephony.md) |

Instructions for the first four rows are in [local-intelligence.md](local-intelligence.md#first-run-on-a-physical-iphone).

## Model evaluation results

None. The reproducible evaluation suite does not exist yet (audit finding E4); see [local-intelligence.md](local-intelligence.md#evaluation-suite-not-built).

## Performance measurements

None. No latency, memory, battery, thermal or cost figure has been measured on a device or against a provider. Test coverage was measured once, at 0.2.0 (29.6%), and has not been re-measured.

## Unverified functionality

- Everything on the physical-device matrix above, including whether the real model loads and answers.
- The real model download from its host and CDN.
- All behaviour of a telephone provider: callback parameters and ordering, signature handling, idempotency headers, reconnection, latency, interruption, cost ([phase-b-requirements.md](phase-b-requirements.md#facts-to-confirm-with-real-calls)).
- VoIP handover and CallKit behaviour in every app state.
- Carrier forwarding on any carrier.
- The attempt limiter and re-lock timing under a changed clock, on a device.
- Accessibility with VoiceOver and Voice Control.
