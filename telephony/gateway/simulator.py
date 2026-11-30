"""A simulated telephone provider for the call state machine.

This produces the events a provider and the gateway would raise during a call, and can make them
arrive the way real callbacks do: twice, late, out of order or not at all. It exists to exercise
call_machine.py without a telephone number, an account or a network.

Nothing here is evidence that a real provider behaves this way. The event shapes come from the
provider documentation summarised in docs/telephony.md and must be verified against real calls in
milestone B.
"""

from __future__ import annotations

import random
from dataclasses import dataclass

from call_machine import CallSession, Event

E = Event


def _provider(name: str, outcome: str | None = None) -> Event:
    return Event(name, outcome)


@dataclass(frozen=True)
class Scenario:
    name: str
    events: tuple[Event, ...]
    final_state: str
    final_transfer: str = "none"
    transfer_attempts: int = 0


ANSWERED = _provider("provider.callAnswered")
SETUP = _provider("provider.relaySetup")
CALL_COMPLETED = _provider("provider.callEnded", "completed")
CONCLUDED = Event("secretary.concluded")
REQUEST_TRANSFER = Event("secretary.transferRequested")
HANDOFF = _provider("provider.relayEnded", "handoff")
RINGING = _provider("provider.transferRinging")
BRIDGED = _provider("provider.transferAnswered")


def _failed_transfer(outcome: str) -> tuple[Event, ...]:
    return (REQUEST_TRANSFER, HANDOFF, RINGING, _provider("provider.transferEnded", outcome), SETUP)


SCENARIOS: tuple[Scenario, ...] = (
    Scenario("message taken, caller hangs up", (ANSWERED, SETUP, CALL_COMPLETED), "completed"),
    Scenario("message taken, secretary ends the call", (ANSWERED, SETUP, CONCLUDED, _provider("provider.relayEnded", "completed"), CALL_COMPLETED), "completed"),
    Scenario("conversation reaches its time limit", (ANSWERED, SETUP, Event("limit.durationReached"), CALL_COMPLETED), "completed"),
    Scenario(
        "transfer accepted by the owner",
        (ANSWERED, SETUP, REQUEST_TRANSFER, HANDOFF, RINGING, BRIDGED, _provider("provider.transferEnded", "completed"), CALL_COMPLETED),
        "completed", "completed", 1,
    ),
    Scenario("transfer accepted, caller hangs up first", (ANSWERED, SETUP, REQUEST_TRANSFER, HANDOFF, RINGING, BRIDGED, CALL_COMPLETED), "completed", "completed", 1),
    Scenario("transfer busy, secretary takes a message", (ANSWERED, SETUP, *_failed_transfer("busy"), CONCLUDED, CALL_COMPLETED), "completed", "failed", 1),
    Scenario("transfer declined, secretary takes a message", (ANSWERED, SETUP, *_failed_transfer("canceled"), CONCLUDED, CALL_COMPLETED), "completed", "failed", 1),
    Scenario("transfer unanswered, provider reports no answer", (ANSWERED, SETUP, *_failed_transfer("noAnswer"), CONCLUDED, CALL_COMPLETED), "completed", "failed", 1),
    Scenario(
        "transfer unresolved, safety timer fires",
        (ANSWERED, SETUP, REQUEST_TRANSFER, HANDOFF, Event("timeout.transfer"), SETUP, CONCLUDED, CALL_COMPLETED),
        "completed", "failed", 1,
    ),
    Scenario(
        "two failed transfers, a third is refused",
        (ANSWERED, SETUP, *_failed_transfer("busy"), *_failed_transfer("noAnswer"), REQUEST_TRANSFER, CONCLUDED, CALL_COMPLETED),
        "completed", "failed", 2,
    ),
    Scenario("caller hangs up while the owner's phone rings", (ANSWERED, SETUP, REQUEST_TRANSFER, HANDOFF, RINGING, CALL_COMPLETED), "completed", "abandoned", 1),
    Scenario("conversation session never starts", (ANSWERED, Event("timeout.relaySetup"), CALL_COMPLETED), "completed"),
    Scenario("conversation session fails mid-call", (ANSWERED, SETUP, _provider("provider.relayEnded", "failed"), CALL_COMPLETED), "completed"),
    Scenario("service paused, call sent to the fallback route", (Event("policy.fallbackRequired"), CALL_COMPLETED), "completed"),
    Scenario("caller hangs up before answer", (_provider("provider.callEnded", "canceled"),), "missed"),
    Scenario("call refused by policy", (Event("policy.rejected"),), "rejected"),
    Scenario("provider reports the call failed", (ANSWERED, SETUP, _provider("provider.callEnded", "failed")), "failed"),
)


def play(scenario: Scenario | tuple[Event, ...], call_id: str = "sim-call") -> CallSession:
    """Apply the events of a scenario, in order, to a new call."""
    session = CallSession(call_id)
    for event in scenario.events if isinstance(scenario, Scenario) else scenario:
        session.apply(event)
    return session


def perturb(
    events: tuple[Event, ...],
    rng: random.Random,
    *,
    duplicate: float = 0.2,
    delay: float = 0.2,
    drop: float = 0.0,
    with_ids: bool = True,
) -> list[Event]:
    """Return the events as an unreliable provider might deliver them.

    Each event may be dropped, delivered again later, or held back and delivered after some of
    the events that followed it. With `with_ids`, every event carries a stable id so replays are
    recognised by id; without ids, replays must be absorbed by the state machine itself.
    """
    tagged = [Event(e.name, e.outcome, f"evt-{i}" if with_ids else None) for i, e in enumerate(events)]
    delivered: list[tuple[float, Event]] = []
    for position, event in enumerate(tagged):
        if rng.random() < drop:
            continue
        slot = float(position)
        if rng.random() < delay:
            slot += rng.uniform(0.5, 3.5)
        delivered.append((slot, event))
        if rng.random() < duplicate:
            delivered.append((slot + rng.uniform(0.1, 4.0), event))
    delivered.sort(key=lambda pair: pair[0])
    return [event for _, event in delivered]
