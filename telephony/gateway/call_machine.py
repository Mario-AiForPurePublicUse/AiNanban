"""Reference implementation of the AiNanBan call state machine.

The machine is defined once, in telephony/spec/call-state-machine.json. This module loads that
file and applies events to one call. It is pure logic: no network, no clock, no secrets. The
telephone gateway (a later milestone) wraps it with I/O; the simulator and the tests in this
folder drive it with scripted and randomly perturbed provider events.

Every event ends in exactly one disposition:

  applied    a transition matched; the state and context changed and effects were produced
  duplicate  the same event id was applied before; nothing happens
  ignored    valid but already implied by the current state (a late or repeated event)
  refused    a transition matched but its guard said no (for example the transfer limit)
  anomaly    the event contradicts the current state; recorded for reconciliation, state unchanged
  terminal   the call already ended; recorded, nothing happens

Only `applied` changes anything, so a duplicated, delayed or reordered event can never repeat an
effect. Malformed events (an unknown name or outcome) raise ValueError: that is a defect in the
code translating provider messages, not something a provider can cause by timing.
"""

from __future__ import annotations

import json
from collections import deque
from dataclasses import dataclass, field
from pathlib import Path

SPEC_PATH = Path(__file__).resolve().parent.parent / "spec" / "call-state-machine.json"

APPLIED = "applied"
DUPLICATE = "duplicate"
IGNORED = "ignored"
REFUSED = "refused"
ANOMALY = "anomaly"
TERMINAL = "terminal"

INITIAL_STATE = "received"


def load_spec(path: Path = SPEC_PATH) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


@dataclass(frozen=True)
class Event:
    name: str
    outcome: str | None = None
    #: Idempotency key. Provider events use the provider's own identifier where it has one.
    event_id: str | None = None

    @property
    def key(self) -> str:
        return f"{self.name}:{self.outcome}" if self.outcome else self.name


@dataclass(frozen=True)
class Result:
    disposition: str
    state: str
    effects: tuple[str, ...] = ()
    detail: str = ""


@dataclass
class CallSession:
    """One call. Create it in `received` when the provider's incoming-call notification is accepted."""

    call_id: str
    spec: dict = field(default_factory=load_spec, repr=False)
    state: str = INITIAL_STATE
    transfer: str = "none"
    transfer_attempts: int = 0
    handoff_confirmed: bool = False
    #: Every event delivered, with its result, in arrival order. This is the call's audit trail.
    history: list[tuple[Event, Result]] = field(default_factory=list)
    _seen_ids: deque = field(default_factory=lambda: deque(maxlen=1024), repr=False)

    def __post_init__(self) -> None:
        self.transfer = self.spec["context"]["transfer"]["initial"]

    @property
    def is_terminal(self) -> bool:
        return self.spec["states"][self.state]["terminal"]

    # MARK: Applying events

    def apply(self, event: Event) -> Result:
        self._validate(event)
        result = self._decide(event)
        self.history.append((event, result))
        return result

    def _decide(self, event: Event) -> Result:
        if event.event_id is not None:
            if event.event_id in self._seen_ids:
                return Result(DUPLICATE, self.state, detail=f"event id {event.event_id} was already applied")
            self._seen_ids.append(event.event_id)

        if self.is_terminal:
            return Result(TERMINAL, self.state, detail=f"{event.key} arrived after the call reached {self.state}")

        guard_failed: str | None = None
        for transition in self.spec["transitions"]:
            if self.state not in transition["from"] or transition["event"] != event.name:
                continue
            outcomes = transition.get("outcomes")
            if outcomes is not None and event.outcome not in outcomes:
                continue
            guard = transition.get("guard")
            if guard is not None and not self._guard(guard):
                guard_failed = guard
                continue
            return self._take(transition)

        if guard_failed is not None:
            return Result(REFUSED, self.state, detail=f"{event.key} refused in {self.state}: {self.spec['guards'][guard_failed]} is false")
        if self._is_ignored(event):
            return Result(IGNORED, self.state, detail=f"{event.key} is already implied by {self.state}")
        return Result(ANOMALY, self.state, detail=f"{event.key} contradicts state {self.state}")

    def _take(self, transition: dict) -> Result:
        for name in transition.get("increments", []):
            setattr(self, _snake(name), getattr(self, _snake(name)) + 1)
        for name, value in transition.get("sets", {}).items():
            setattr(self, _snake(name), value)
        self.state = transition["to"]
        return Result(APPLIED, self.state, tuple(transition.get("effects", [])))

    def _guard(self, name: str) -> bool:
        if name == "transferAllowed":
            return self.transfer_attempts < self.spec["defaults"]["maxTransferAttempts"]
        if name == "handoffUnconfirmed":
            return not self.handoff_confirmed
        if name == "handoffConfirmed":
            return self.handoff_confirmed
        raise ValueError(f"guard {name} is declared in the specification but not implemented")

    def _is_ignored(self, event: Event) -> bool:
        ignored = self.spec["ignored"]
        if event.name in ignored["everywhereElse"]:
            return True
        entries = ignored["byState"].get(self.state, [])
        return event.name in entries or event.key in entries

    def _validate(self, event: Event) -> None:
        definition = self.spec["events"].get(event.name)
        if definition is None:
            raise ValueError(f"unknown event {event.name!r}")
        allowed = definition.get("outcomes")
        if allowed is None and event.outcome is not None:
            raise ValueError(f"event {event.name} takes no outcome, got {event.outcome!r}")
        if allowed is not None and event.outcome not in allowed:
            raise ValueError(f"event {event.name} needs an outcome from {allowed}, got {event.outcome!r}")


def _snake(name: str) -> str:
    return "".join(f"_{c.lower()}" if c.isupper() else c for c in name)


def restore(
    call_id: str, *, state: str, transfer: str, transfer_attempts: int, handoff_confirmed: bool,
    seen_event_ids: list[str] = (), spec: dict | None = None,
) -> CallSession:
    """Rebuilds a call from what was saved, so a restarted gateway continues exactly where it stopped.

    `seen_event_ids` are the idempotency keys already applied, oldest first, so an event delivered
    again after the restart is still recognised as a duplicate.
    """
    session = CallSession(call_id, spec=spec) if spec is not None else CallSession(call_id)
    if state not in session.spec["states"]:
        raise ValueError(f"saved state {state!r} is not in the specification")
    session.state = state
    session.transfer = transfer
    session.transfer_attempts = transfer_attempts
    session.handoff_confirmed = handoff_confirmed
    session._seen_ids.extend(seen_event_ids)
    return session
