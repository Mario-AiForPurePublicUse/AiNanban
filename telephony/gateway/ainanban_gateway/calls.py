"""The calls: opening them, applying events to their state machine, keeping deadlines, recovering.

Every change to a call is one transaction: the new state, the audit entry for the event and the
deadlines that follow from it are saved together or not at all, so a crash can never leave a call in
a state its history does not explain. The state machine itself (`call_machine`) stays pure; this
module is the only place that connects it to storage and to time.

Only provider events can mark a call answered, bridged or completed. Deadlines raise internal events
(`timeout.relaySetup`, `timeout.transfer`, `limit.durationReached`) that can only ask, wait or give
up, exactly as the specification says.
"""

from __future__ import annotations

import logging
import math
import time
import uuid
from dataclasses import dataclass, field
from typing import Callable

import call_machine
from call_machine import APPLIED, Event, Result

from .config import Settings
from .errors import GatewayError
from .logging_setup import log
from .store import Call, Customer, FollowUp, Store

logger = logging.getLogger("ainanban.gateway")

#: Deadline kinds and the internal event each one raises.
DEADLINE_EVENTS = {
    "relay_setup": "timeout.relaySetup",
    "transfer": "timeout.transfer",
    "duration": "limit.durationReached",
}


@dataclass
class Applied:
    call: Call
    result: Result
    event: Event

    @property
    def effects(self) -> tuple[str, ...]:
        return self.result.effects


@dataclass
class IncomingDecision:
    #: "conversation" starts the secretary, "fallback" routes the call elsewhere, "reject" refuses it.
    action: str
    customer_id: str | None
    reason: str


@dataclass
class RecoveryReport:
    applied: list[Applied] = field(default_factory=list)
    #: Calls still open long after they should have ended, whose true state only the provider knows.
    stale: list[Call] = field(default_factory=list)


class CallService:
    def __init__(self, store: Store, settings: Settings, clock: Callable[[], float] = time.time):
        self.store = store
        self.settings = settings
        self.clock = clock
        self.spec = settings.machine_spec()
        self._terminal = {name for name, state in self.spec["states"].items() if state["terminal"]}

    # MARK: Incoming calls

    def decide_incoming(self, called_number: str) -> IncomingDecision:
        customer_id = self.store.customer_for_number(called_number)
        if customer_id is None:
            return IncomingDecision("reject", None, "the called number is not assigned to any customer")
        customer = self.store.customer(customer_id)
        assert customer is not None
        if customer.suspended:
            return IncomingDecision("fallback", customer_id, "the account is suspended")
        if customer.screening == "paused":
            return IncomingDecision("fallback", customer_id, "the customer paused screening")
        limit = customer.minutes_limit if customer.minutes_limit is not None else self.settings.per_customer_incoming_minutes
        if limit is not None and customer.minutes_used >= limit:
            return IncomingDecision("fallback", customer_id, "the customer's incoming minutes are used up")
        return IncomingDecision("conversation", customer_id, "")

    def open_call(self, *, provider_call_id: str, customer_id: str, caller_number: str | None, is_test: bool = False) -> tuple[Call, bool]:
        """Records an incoming call in `received`. The same provider call id returns the call already recorded."""
        now = self.clock()
        call = Call(
            id=str(uuid.uuid4()), customer_id=customer_id, provider_call_id=provider_call_id, state=call_machine.INITIAL_STATE,
            transfer=self.spec["context"]["transfer"]["initial"], started_at=now, caller_number=caller_number, is_test=is_test,
        )
        with self.store.transaction():
            stored, created = self.store.create_call(call)
            if created:
                self.store.append_event(stored.id, at=now, name="incoming", outcome=None, event_id=f"incoming:{provider_call_id}", disposition=APPLIED, state_after=stored.state, detail="incoming call accepted")
        return stored, created

    # MARK: Events

    def session(self, call: Call) -> call_machine.CallSession:
        return call_machine.restore(
            call.id, state=call.state, transfer=call.transfer, transfer_attempts=call.transfer_attempts,
            handoff_confirmed=call.handoff_confirmed, seen_event_ids=self.store.seen_event_ids(call.id), spec=self.spec,
        )

    def apply(self, call_id: str, event: Event, *, duration_seconds: int | None = None) -> Applied:
        """Applies one event atomically. Raises `ValueError` for a malformed event (a defect in whatever translated it)."""
        now = self.clock()
        with self.store.transaction():
            call = self.store.call(call_id)
            if call is None:
                raise GatewayError("not_found", "storage", "no such call")
            before = call.state
            session = self.session(call)
            result = session.apply(event)
            self.store.append_event(
                call.id, at=now, name=event.name, outcome=event.outcome, event_id=event.event_id,
                disposition=result.disposition, state_after=result.state, detail=result.detail,
            )
            if result.disposition == APPLIED:
                call.state = session.state
                call.transfer = session.transfer
                call.transfer_attempts = session.transfer_attempts
                call.handoff_confirmed = session.handoff_confirmed
                self._after_applied(call, event, result, before, now, duration_seconds)
                self.store.save_call(call)
        log(logger, logging.INFO, "call.event", call_id=call.id, event=event.key, disposition=result.disposition, state=result.state, effects=list(result.effects))
        return Applied(call, result, event)

    def _after_applied(self, call: Call, event: Event, result: Result, before: str, now: float, duration_seconds: int | None) -> None:
        defaults = self.spec["defaults"]
        if "armRelayWatchdog" in result.effects:
            self.store.set_deadline(call.id, "relay_setup", now + defaults["relaySetupSeconds"])
        if "armTransferWatchdog" in result.effects:
            self.store.set_deadline(call.id, "transfer", now + defaults["transferWatchdogSeconds"])
        if call.state == "conversing" and before != "conversing":
            self.store.set_deadline(call.id, "duration", now + defaults["maxConversationSeconds"])
        # A deadline only lives while the state it guards does.
        guarded = {"relay_setup": ("connected", "transferFailed"), "transfer": ("transferPending", "transferRinging"), "duration": ("conversing",)}
        for kind, states in guarded.items():
            if call.state not in states:
                self.store.clear_deadlines(call.id, (kind,))
        if "finalizeRecord" in result.effects:
            self._finalize(call, event, now, duration_seconds)

    def _finalize(self, call: Call, event: Event, now: float, duration_seconds: int | None) -> None:
        self.store.clear_deadlines(call.id)
        call.ended_at = now
        # Duration is only ever what the provider reported when it ended the call.
        if event.name == "provider.callEnded" and duration_seconds is not None:
            call.duration_seconds = duration_seconds
            self.store.add_usage_minutes(call.customer_id, duration_seconds / 60)
        if not call.summary:
            call.summary = self._default_summary(call)
        # What was said is not kept once the call is over.
        call.conversation = None

    @staticmethod
    def _default_summary(call: Call) -> str:
        return {
            "rejected": "The call was refused before it was answered.",
            "missed": "The caller hung up before the call was answered.",
            "failed": "The call failed.",
            "completed": "The call ended without a message.",
        }.get(call.state, "The call ended.")

    # MARK: Deadlines and recovery

    def sweep(self, now: float | None = None) -> list[Applied]:
        """Raises the internal event for every deadline that has passed. Safe to call repeatedly."""
        now = self.clock() if now is None else now
        applied: list[Applied] = []
        for call_id, kind, due in self.store.due_deadlines(now):
            event = Event(DEADLINE_EVENTS[kind], event_id=f"{DEADLINE_EVENTS[kind]}:{call_id}:{due}")
            applied.append(self.apply(call_id, event))
            # A deadline that has fired is consumed, even if the state machine ignored the event.
            self.store.clear_deadlines(call_id, (kind,))
        return applied

    def recover(self, now: float | None = None) -> RecoveryReport:
        """Run once at start. Fires overdue deadlines, then reports calls whose state nothing can explain."""
        now = self.clock() if now is None else now
        report = RecoveryReport(applied=self.sweep(now))
        defaults = self.spec["defaults"]
        patience = defaults["maxConversationSeconds"] + defaults["transferWatchdogSeconds"] + defaults["relaySetupSeconds"]
        for call in self.store.open_calls(self._terminal):
            if now - call.started_at > patience and not self.store.deadlines(call.id):
                self.store.append_event(
                    call.id, at=now, name="recovery.stale", outcome=None, event_id=None, disposition="anomaly", state_after=call.state,
                    detail=f"still {call.state} {int(now - call.started_at)} seconds after it started; only the provider can say how it ended",
                )
                report.stale.append(call)
        if report.applied or report.stale:
            log(logger, logging.WARNING, "recovery", applied=len(report.applied), stale=len(report.stale))
        return report

    # MARK: What the secretary learns and records

    def record_outcome(
        self, call_id: str, *, category: str | None = None, caller_name: str | None = None, summary: str | None = None,
        information_used: list[str] = (), actions_proposed: list[str] = (), actions_completed: list[str] = (), decisions: list[dict] = (),
    ) -> Call:
        with self.store.transaction():
            call = self.store.call(call_id)
            if call is None:
                raise GatewayError("not_found", "storage", "no such call")
            if category:
                call.category = category
            if caller_name:
                call.caller_name = caller_name
            if summary:
                call.summary = summary
            for target, additions in ((call.information_used, information_used), (call.actions_proposed, actions_proposed), (call.actions_completed, actions_completed)):
                for item in additions:
                    if item not in target:
                        target.append(item)
            call.permission_decisions.extend(decisions)
            self.store.save_call(call)
        return call

    def note(self, call_id: str, name: str, detail: str) -> None:
        """Adds an entry to the call's audit trail that is not a state machine event (a failure, a refusal)."""
        call = self.store.call(call_id)
        self.store.append_event(
            call_id, at=self.clock(), name=name, outcome=None, event_id=None, disposition="noted",
            state_after=call.state if call else "unknown", detail=detail,
        )

    def save_conversation(self, call_id: str, conversation: dict) -> None:
        with self.store.transaction():
            call = self.store.call(call_id)
            if call is not None and call.state not in self._terminal:
                call.conversation = conversation
                self.store.save_call(call)

    def add_followup(self, call: Call, kind: str, detail: str) -> FollowUp:
        followup = FollowUp(id=str(uuid.uuid4()), call_id=call.id, customer_id=call.customer_id, kind=kind, status="open", detail=detail, created_at=self.clock())
        self.store.add_followup(followup)
        return followup

    def is_terminal(self, state: str) -> bool:
        return state in self._terminal
