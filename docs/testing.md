# Testing

How to run every test, what each suite proves, what has been run on a physical device, and what is **unverified**. Results below are from 2026-11-29 on the iPhone 17 simulator (iOS 27.2) and Python 3.15, at version 0.5.0.

## Automated tests

### Swift (393 tests, plus 1 that only runs on a physical iPhone)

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
| Runtime selection (`RuntimeSelectionTests`, 22) | The engine is chosen before any model call: MLX only on a device with Metal, the demonstration engine only in the Simulator, unavailable otherwise; the Simulator never reaches MLX; a verified model survives a build that cannot run it; install, runtime and loaded states stay separate; the demonstration engine is deterministic, labelled and cancellable |
| Permissions and actions (`PermissionEngineTests`, `ActionCenterTests`, `SecretaryToolTests`, `AvailabilityPlannerTests`) | Every row of the permission matrix; the tool definitions and their validation (time zones, offsets, all-day, horizons); the action lifecycle including approval bound to exact parameters, expiry, single use, recheck before writing, persist-before-execute, never retrying an uncertain outcome and reconciling after a restart; duplicate proposals; account isolation; DST-safe availability. Run against in-memory services in the Simulator |
| Persistence (`PersistenceMigrationTests`) | Memory read from the old and new shapes, tolerant decoders, account claim and quarantine for memory and commitments, stable case-insensitive account keys |
| Messaging (`MessagingTests`, 40 in 8 classes) | Tool-call filtering, saved and restored conversations, retention and pruning, the 1000-message cap and off-main-thread saves, account isolation, new, open and delete, retry and regenerate without repeating the owner's message or an action, stopped answers proposing nothing, action cards surviving a relaunch, the demonstration script's proposals passing the real validator, glass style rules, export of conversations |
| Voice (`VoiceTests`, 40) | Permissions (denied, restricted, requested, refused, ended during the prompt), on-device-only recognition, partial transcripts never acting, the microphone closed while speaking, streaming speech, interrupt, mute, end, leaving the app, a call or Siri, route loss, reading aloud, real failure reasons, voice actions waiting for approval. Hardware is faked |
| Model qualification (`QualificationTests`, 16) | The 57 scenarios are well formed and passable, the evaluator scores correct and incorrect replies as the scenarios say, thresholds. **No model is involved** |
| Release history (27 tests) | The bundled history decodes; its newest entry equals the installed version and build; versions and builds descend; every release has notes; customer text carries no internal detail; no engineering notes in the bundle; unreadable data, a missing resource and an unknown schema fail with their reason; every What's New rule (new customer, update, downgrade, unreadable versions, never a newer version, never twice) |

### Python (262 tests: 76 standard library, 186 in the gateway's own environment)

```bash
python3 scripts/check_repo.py                           # everything below, plus doc links and the secret scan (the pre-commit hook)
python3 -m unittest discover -s scripts -v             # 76 tests: release checks (39), build validator (13), repository checks (14), hand-over rehearsal (10)
telephony/gateway/.venv/bin/python -m unittest discover -s telephony/gateway -v   # 186 tests (needs the gateway's environment)
```

| Suite | What is checked |
| --- | --- |
| `scripts/test_release.py` | The real repository is consistent; a wrong marketing version, build, README, hand-edited changelog or stale bundled history is detected; missing release notes, a misspelled category, internal detail in customer text, out-of-order versions, a build that does not increase, a released version without date or evidence, and a compatibility mismatch are each detected; `sync` repairs everything; engineering notes never reach the bundle; the tests do not depend on the current version or whether it is released. A throwaway git repository checks `--tags`: a tag created before the commit that sets the version, a missing tag, a wrong commit and a tag on an unreleased entry are each reported |
| `telephony/gateway/test_call_machine.py` | The specification is well formed (every state reachable and able to finish, terminal states have no way out); 17 scripted calls end where they should; duplicate, late and reordered events change nothing; a confirmed transfer answer beats a safety timer; a third transfer is refused; terminal states absorb everything; and, over 300 random seeds per scenario, duplicated, delayed and dropped events never violate the invariants |
| `scripts/test_validate_build.py`, `scripts/test_check_repo.py`, `scripts/test_handover.py` | A built app is refused when it holds a stub, lacks MLX or its shaders, mixes platforms, or disagrees with the release data; links, anchors and secrets are found and placeholders are not; the printed commit, tag and push command stops at the first failure in throwaway repositories (a failing check, a hook that blocks the commit, an existing tag, a tag on the wrong commit, a missing remote) |
| `telephony/gateway/test_gateway_unit.py`, `test_gateway_http.py`, `test_gateway_live.py` | The gateway: see [its README](../telephony/gateway/README.md#test-it) (153 tests; simulated provider; one run over a real loopback socket) |
| `telephony/gateway/test_contract.py` | The OpenAPI document's references resolve, operations are unique and documented, provider endpoints use the signature and customer endpoints the token, mutating requests carry an idempotency key, no real host is baked in, and the state lists equal the specification |

The randomized tests were checked by mutation: planting two violations in a copy of the specification (an internal event that completes a call, one that bridges it) made hundreds of generated streams fail.

All telephone tests use **simulated** events and a made-up signing secret. They show the logic is consistent, not that a provider behaves this way.

### Results, 2026-11-29

| Run | Result |
| --- | --- |
| Swift, full suite, iPhone 17 simulator | 393 pass, 0 fail, 1 skipped (the device-only qualification run, skipped with its reason). The real project with the MLX packages linked. The Simulator is shut down by the runner and has to be booted again |
| Python, scripts | 76 of 76 pass |
| Python, gateway | 186 of 186 pass |
| `check_repo.py` | Passes: release data, 0.5.0 (build 5, unreleased), doc links in every file, no exposed secrets |
| Release device build | Built for a generic iOS device in Release and validated with `scripts/validate_build.py`: see the 0.5.0 record in [development-environments.md](development-environments.md) |

An earlier run of the real project that was built unsigned reported 142 passing and 10 failing; all ten were the Keychain entitlement error above, and the same suites passed once the build was signed.

## Build verification

The whole project, including the real MLX engine and every MLX package, builds for a generic iOS device with no errors and produces `default.metallib` (4.7 MB). This is a build result. It says nothing about whether the model loads or answers.

## Integration tests

None exist. There is no backend, provider or hosted model to integrate with. Milestone B adds tests that replay payloads recorded from real calls.

## Regression tests

Every defect found so far has a test that fails without the fix: the Settings freeze (`UnblockedTests`, `VoiceCatalogTests`), the chat stuck on "replying" after an error, data loss from an unreadable file (`PersistedValueSafetyTests`), the 0.4.0 What's New rules, the stub engine reaching a simulator (`scripts/test_validate_build.py`), MLX being reached in the Simulator (`RuntimeSelectionTests`), an error from a voice service being re-labelled (`VoiceConversationTests`), the demonstration script proposing something the validator rejects, a regenerated answer repeating an action. One defect has no automated test: the speech-permission callback that trapped on the main actor (found by running in the Simulator); the callbacks are tested only through fakes. The pre-commit hook runs `scripts/check_repo.py`.

## Security tests

Unit-level only: attempt limiting, re-lock, password change, unreadable-file safety, download integrity and HTTPS-only redirects, file names that escape the model folder, export without credentials, and the telephone invariants (simulated). No penetration test, no VoiceOver audit and no review by an independent party has been done (audit findings S1, U2).

## Physical-device test matrix

A paired iPhone 17 exists; nothing has been run on it because the build needs the owner's signing team ([what the owner does](development-environments.md#running-on-a-physical-iphone)). No signing team, provisioning profile or registered bundle identifier is available to this project.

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
| About screen and What's New on a device, VoiceOver, Dynamic Type | Not run (the chat was checked at the largest text size and in dark mode in the Simulator only) |
| Voice: microphone, on-device recognition, speech, route changes, an incoming call | Not run ([checklist](voice.md#checking-it-on-a-device)) |
| Real Calendar, Reminders and Contacts through the action pipeline | Not run |
| Model qualification run (57 scenarios) | Not run ([how](model-qualification.md#how-to-run-it-on-a-device)) |
| Speed, memory, battery, thermal state for download, load, first token and generation | Not run |
| Telephone conditions (locked, backgrounded, terminated, force-quit, network loss) | Not run. See [telephony.md](telephony.md) |

Instructions for the first four rows are in [local-intelligence.md](local-intelligence.md#first-run-on-a-physical-iphone).

## Model evaluation results

None. The suite exists (57 scenarios, thresholds and a device runner) and has **never been run against the model**; see [model-qualification.md](model-qualification.md).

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
- Voice on a device, the action pipeline on the real Calendar and Reminders, and Liquid Glass on older systems.
- Any claim that the on-device model answers well: the qualification suite has not been run.
