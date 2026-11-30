# 0004. The call state machine is defined once, as data

**Status:** Accepted. Implemented as a reference in Python; exercised only against simulated events.

## Decision

[telephony/spec/call-state-machine.json](../../telephony/spec/call-state-machine.json) defines states, events, guards, transitions, effects, tolerated late events and invariants. The reference implementation in `telephony/gateway/call_machine.py` loads it, and the tests check the implementation, the simulator and the API contract against it. The Swift app does not implement the machine.

## Rules the specification encodes

- Only provider events can establish that a call was answered, that the owner was bridged, or that the call completed. Internal decisions and timers can request, wait or give up.
- Every event ends in one disposition: `applied`, `duplicate`, `ignored` (already implied), `refused` (a guard said no), `anomaly` (contradicts the state; recorded, state unchanged) or `terminal`. Only `applied` changes state or produces an effect, so a duplicated, delayed or reordered event cannot repeat an action.
- Terminal states (`completed`, `missed`, `failed`, `rejected`) absorb everything.
- A failed transfer is `failed`, never `completed`, and returns the caller to the secretary; at most two transfers are allowed per call.

## Reasons

- The gateway and the app must agree on state names, and a data file both can be tested against is cheaper than two implementations kept in step.
- The invariants are checked by tests that replay thousands of randomly duplicated, delayed and dropped event streams. Planting a violation in a copy of the specification made those tests fail, which shows they detect what they claim to.

## Consequences

- No Swift decoding types exist yet. The app needs call records only from milestone F; the API contract test already pins the state and transfer-status lists.
- The numeric defaults in the specification (two transfers, ten seconds to start a session, 45 seconds transfer safety timer, 600 seconds conversation limit) are design values. None was measured.
- Real provider behaviour may require new states or events. Changing the specification raises its version, which `scripts/release.py check` compares with `release/releases.json`.
