"""Tests for the call state machine specification, its reference implementation and the simulator.

Run from the repository root:  python3 -m unittest discover -s telephony/gateway -v
"""

from __future__ import annotations

import random
import unittest
from collections import defaultdict, deque

import call_machine
import simulator
from call_machine import ANOMALY, APPLIED, DUPLICATE, IGNORED, REFUSED, TERMINAL, CallSession, Event

SPEC = call_machine.load_spec()
STATES = SPEC["states"]
TERMINAL_STATES = {name for name, state in STATES.items() if state["terminal"]}


def provider(name: str, outcome: str | None = None, event_id: str | None = None) -> Event:
    return Event(name, outcome, event_id)


class SpecificationIsWellFormed(unittest.TestCase):
    def test_every_transition_refers_to_declared_things(self):
        for transition in SPEC["transitions"]:
            with self.subTest(transition=transition):
                for state in transition["from"] + [transition["to"]]:
                    self.assertIn(state, STATES)
                self.assertIn(transition["event"], SPEC["events"])
                allowed = SPEC["events"][transition["event"]].get("outcomes")
                if "outcomes" in transition:
                    self.assertIsNotNone(allowed, "an outcome filter on an event without outcomes")
                    self.assertTrue(set(transition["outcomes"]) <= set(allowed))
                if "guard" in transition:
                    self.assertIn(transition["guard"], SPEC["guards"])
                for effect in transition.get("effects", []):
                    self.assertIn(effect, SPEC["effects"])
                for name, value in transition.get("sets", {}).items():
                    self.assertIn(name, SPEC["context"])
                    values = SPEC["context"][name].get("values")
                    if values:
                        self.assertIn(value, values)
                for name in transition.get("increments", []):
                    self.assertIn(name, SPEC["context"])

    def test_terminal_states_have_no_way_out(self):
        for transition in SPEC["transitions"]:
            for state in transition["from"]:
                self.assertNotIn(state, TERMINAL_STATES, f"{transition['event']} leaves terminal state {state}")

    def test_ignored_entries_name_real_states_and_events(self):
        ignored = SPEC["ignored"]
        for name in ignored["everywhereElse"]:
            self.assertIn(name, SPEC["events"])
        for state, entries in ignored["byState"].items():
            self.assertIn(state, STATES)
            self.assertNotIn(state, TERMINAL_STATES, "terminal states ignore everything already")
            for entry in entries:
                name, _, outcome = entry.partition(":")
                self.assertIn(name, SPEC["events"])
                if outcome:
                    self.assertIn(outcome, SPEC["events"][name]["outcomes"])

    def test_every_state_is_reachable_and_can_finish(self):
        forward, backward = defaultdict(set), defaultdict(set)
        for transition in SPEC["transitions"]:
            for state in transition["from"]:
                forward[state].add(transition["to"])
                backward[transition["to"]].add(state)

        def closure(start: set[str], edges) -> set[str]:
            seen, queue = set(start), deque(start)
            while queue:
                for nxt in edges[queue.popleft()]:
                    if nxt not in seen:
                        seen.add(nxt)
                        queue.append(nxt)
            return seen

        self.assertEqual(closure({call_machine.INITIAL_STATE}, forward), set(STATES), "unreachable state")
        self.assertEqual(closure(TERMINAL_STATES, backward), set(STATES), "a state from which a call can never end")

    def test_every_declared_guard_is_implemented(self):
        session = CallSession("guards")
        for name in SPEC["guards"]:
            self.assertIsInstance(session._guard(name), bool)

    def test_every_provider_outcome_of_the_final_status_is_handled_from_the_first_state(self):
        for outcome in SPEC["events"]["provider.callEnded"]["outcomes"]:
            session = CallSession("final")
            result = session.apply(provider("provider.callEnded", outcome))
            self.assertEqual(result.disposition, APPLIED, outcome)
            self.assertIn(session.state, TERMINAL_STATES)


class Scenarios(unittest.TestCase):
    def test_scripted_scenarios_end_where_they_should(self):
        for scenario in simulator.SCENARIOS:
            with self.subTest(scenario.name):
                session = simulator.play(scenario)
                self.assertEqual(session.state, scenario.final_state)
                self.assertEqual(session.transfer, scenario.final_transfer)
                self.assertEqual(session.transfer_attempts, scenario.transfer_attempts)
                self.assertEqual([r.disposition for _, r in session.history if r.disposition not in (APPLIED, REFUSED, IGNORED)], [], "scripted events should not be anomalies or duplicates")

    def test_scripted_scenarios_cover_every_terminal_state(self):
        self.assertEqual({s.final_state for s in simulator.SCENARIOS}, TERMINAL_STATES)

    def test_a_third_transfer_is_refused_and_the_secretary_keeps_the_call(self):
        scenario = next(s for s in simulator.SCENARIOS if s.name.startswith("two failed transfers"))
        session = simulator.play(scenario)
        refused = [(e, r) for e, r in session.history if r.disposition == REFUSED]
        self.assertEqual([e.name for e, _ in refused], ["secretary.transferRequested"])
        self.assertEqual(refused[0][1].state, "conversing")
        self.assertEqual(refused[0][1].effects, ())

    def test_a_failed_transfer_is_never_reported_as_completed(self):
        for name in ("busy", "declined", "unanswered", "safety timer"):
            scenario = next(s for s in simulator.SCENARIOS if name in s.name)
            session = simulator.play(scenario)
            self.assertEqual(session.transfer, "failed", scenario.name)

    def test_transfer_effects_happen_once_and_in_order(self):
        session = simulator.play(next(s for s in simulator.SCENARIOS if s.name == "transfer accepted by the owner"))
        effects = [effect for _, r in session.history for effect in r.effects]
        self.assertEqual(effects, ["armRelayWatchdog", "endRelayWithHandoff", "armTransferWatchdog", "dialRegisteredClient", "finalizeRecord"])


class UnreliableDelivery(unittest.TestCase):
    def test_a_replayed_event_id_changes_nothing(self):
        session = CallSession("dup")
        first = session.apply(provider("provider.callAnswered", event_id="a"))
        again = session.apply(provider("provider.callAnswered", event_id="a"))
        self.assertEqual(first.disposition, APPLIED)
        self.assertEqual((again.disposition, again.state, again.effects), (DUPLICATE, "connected", ()))

    def test_replays_without_ids_are_absorbed_by_the_machine(self):
        for scenario in simulator.SCENARIOS:
            with self.subTest(scenario.name):
                once = simulator.play(scenario)
                doubled = CallSession("doubled")
                for event in scenario.events:
                    doubled.apply(event)
                    doubled.apply(event)
                effects_once = [e for _, r in once.history for e in r.effects]
                effects_twice = [e for _, r in doubled.history for e in r.effects]
                self.assertEqual(effects_twice, effects_once, "a repeated event repeated an effect")
                self.assertEqual(doubled.state, once.state)

    def test_a_late_answer_notice_after_the_conversation_started_is_ignored(self):
        session = CallSession("late")
        session.apply(provider("provider.relaySetup"))
        result = session.apply(provider("provider.callAnswered"))
        self.assertEqual((result.disposition, session.state), (IGNORED, "conversing"))

    def test_the_conversation_starting_implies_the_call_was_answered(self):
        session = CallSession("implied")
        self.assertEqual(session.apply(provider("provider.relaySetup")).disposition, APPLIED)
        self.assertEqual(session.state, "conversing")

    def test_late_transfer_notices_after_the_secretary_resumed_are_ignored(self):
        session = simulator.play((simulator.ANSWERED, simulator.SETUP, *simulator._failed_transfer("busy")))
        self.assertEqual(session.state, "conversing")
        for event in (provider("provider.transferRinging"), provider("provider.transferEnded", "busy"), provider("provider.relayEnded", "handoff")):
            self.assertEqual(session.apply(event).disposition, IGNORED, event.key)
        self.assertEqual(session.state, "conversing")

    def test_a_confirmed_answer_beats_the_safety_timer(self):
        session = simulator.play((simulator.ANSWERED, simulator.SETUP, simulator.REQUEST_TRANSFER, simulator.HANDOFF, Event("timeout.transfer")))
        self.assertEqual(session.state, "transferFailed")
        result = session.apply(simulator.BRIDGED)
        self.assertEqual((result.disposition, session.state, session.transfer), (APPLIED, "bridged", "bridged"))

    def test_an_answered_transfer_while_the_secretary_is_talking_is_an_anomaly(self):
        session = simulator.play((simulator.ANSWERED, simulator.SETUP))
        result = session.apply(simulator.BRIDGED)
        self.assertEqual((result.disposition, result.effects, session.state), (ANOMALY, (), "conversing"))

    def test_terminal_states_absorb_everything(self):
        session = simulator.play((simulator.ANSWERED, simulator.SETUP, simulator.CALL_COMPLETED))
        self.assertEqual(session.state, "completed")
        for event in (simulator.SETUP, simulator.BRIDGED, provider("provider.callEnded", "failed"), Event("policy.fallbackRequired")):
            result = session.apply(event)
            self.assertEqual((result.disposition, result.state, result.effects), (TERMINAL, "completed", ()))

    def test_malformed_events_are_rejected_loudly(self):
        session = CallSession("bad")
        with self.assertRaises(ValueError):
            session.apply(Event("provider.noSuchEvent"))
        with self.assertRaises(ValueError):
            session.apply(Event("provider.callEnded"))
        with self.assertRaises(ValueError):
            session.apply(Event("provider.callEnded", "exploded"))
        with self.assertRaises(ValueError):
            session.apply(Event("provider.callAnswered", "completed"))


class InvariantsUnderRandomDelivery(unittest.TestCase):
    """Whatever order, duplication or loss the provider inflicts, the spec's invariants hold."""

    SEEDS = 300

    def check_invariants(self, session: CallSession, delivered: set[str]) -> None:
        if session.state == "completed":
            self.assertIn("provider.callEnded:completed", delivered, "completed without a provider completion")
        if session.state == "bridged" or session.transfer in ("bridged", "completed", "interrupted"):
            self.assertIn("provider.transferAnswered", delivered, "bridged without a provider confirmation")
        if session.state == "conversing":
            self.assertIn("provider.relaySetup", delivered, "conversing without the session starting")
        self.assertLessEqual(session.transfer_attempts, SPEC["defaults"]["maxTransferAttempts"])

    def run_stream(self, stream: list[Event]) -> CallSession:
        session = CallSession("fuzz")
        delivered: set[str] = set()
        terminal_seen = False
        for event in stream:
            before = session.state
            result = session.apply(event)
            delivered.add(event.key)
            if terminal_seen:
                self.assertIn(result.disposition, (TERMINAL, DUPLICATE), "an event changed a call that had already ended")
                self.assertEqual(session.state, before)
            if result.disposition != APPLIED:
                self.assertEqual((result.effects, session.state), ((), before), f"{result.disposition} changed something")
            self.check_invariants(session, delivered)
            terminal_seen = terminal_seen or session.is_terminal
        return session

    def test_random_duplication_delay_and_loss(self):
        for scenario in simulator.SCENARIOS:
            for with_ids in (True, False):
                for seed in range(self.SEEDS):
                    rng = random.Random(f"{scenario.name}/{with_ids}/{seed}")
                    stream = simulator.perturb(scenario.events, rng, duplicate=0.25, delay=0.3, drop=0.1, with_ids=with_ids)
                    with self.subTest(scenario=scenario.name, ids=with_ids, seed=seed):
                        self.run_stream(stream)

    def test_delay_and_duplication_alone_never_break_a_call_that_ends(self):
        for scenario in simulator.SCENARIOS:
            for seed in range(self.SEEDS):
                rng = random.Random(f"nodrop/{scenario.name}/{seed}")
                stream = simulator.perturb(scenario.events, rng, duplicate=0.3, delay=0.4, drop=0.0)
                with self.subTest(scenario=scenario.name, seed=seed):
                    session = self.run_stream(stream)
                    self.assertTrue(session.is_terminal, f"stuck in {session.state}; the final provider event never arrived or was ignored")


if __name__ == "__main__":
    unittest.main()
