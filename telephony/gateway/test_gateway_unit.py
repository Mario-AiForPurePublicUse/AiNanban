"""Unit tests for the gateway's building blocks: configuration, signatures, authentication, limits,
logging, storage, the call service, the provider adapter, the profile and the secretary.

Run from the repository root with the gateway's environment:
    telephony/gateway/.venv/bin/python -m unittest discover -s telephony/gateway -v
Everything is simulated; nothing contacts a telephone provider.
"""

from __future__ import annotations

import asyncio
import io
import json
import logging
import re
import sqlite3
import tempfile
import unittest
import xml.etree.ElementTree as ET
from datetime import datetime, timedelta, timezone
from pathlib import Path

import gateway_testkit as kit  # skips this module when the gateway's dependencies are not installed
from gateway_testkit import FakeClock, item, profile_body

import call_machine
from call_machine import APPLIED, DUPLICATE, IGNORED, Event
from ainanban_gateway import auth, limits, logging_setup, signature
from ainanban_gateway.calls import CallService
from ainanban_gateway.config import ConfigurationError, Settings, load_env_file
from ainanban_gateway.errors import CODES, GatewayError
from ainanban_gateway.profile import ProfileService, TelephoneProfile, active_view
from ainanban_gateway.provider import TwilioProvider
from ainanban_gateway.secretary import (
    ConversationContext, ScriptedSecretary, classify, extract_name, extract_number, greeting_for, reason_without_introduction,
)
from ainanban_gateway.profile import ProfileView
from ainanban_gateway.store import Call, Store, StoreError, MIGRATIONS

ROOT = Path(__file__).resolve().parents[2]


# MARK: Configuration

class ConfigurationTests(unittest.TestCase):
    def test_a_local_test_configuration_is_accepted(self):
        kit.settings().validate()

    def test_a_missing_signing_secret_is_refused_outside_production_too(self):
        with self.assertRaises(ConfigurationError) as caught:
            kit.settings(provider_auth_token="").validate()
        self.assertIn("TWILIO_AUTH_TOKEN", str(caught.exception))

    def test_production_lists_every_problem_at_once(self):
        with self.assertRaises(ConfigurationError) as caught:
            Settings(environment="production", provider_auth_token="REPLACE_ME", customer_token_secret="dev").validate()
        problems = " | ".join(caught.exception.problems)
        for expected in ("PUBLIC_BASE_URL", "PUBLIC_WEBSOCKET_URL", "TWILIO_AUTH_TOKEN", "CUSTOMER_TOKEN_DEV_SECRET"):
            self.assertIn(expected, problems)

    def test_production_without_an_identity_verifier_does_not_start(self):
        with self.assertRaises(ConfigurationError) as caught:
            Settings(environment="production", provider_auth_token="real-looking-token", public_base_url="https://gw.real.example", public_websocket_url="wss://gw.real.example/v1/relay").validate()
        self.assertIn("identity provider", str(caught.exception))

    def test_recording_audio_is_refused(self):
        with self.assertRaises(ConfigurationError) as caught:
            kit.settings(record_audio=True).validate()
        self.assertIn("never recorded", str(caught.exception))

    def test_database_urls(self):
        self.assertEqual(Settings.from_env({"DATABASE_URL": "sqlite:///some/where.sqlite3"}).database_path, "some/where.sqlite3")
        with self.assertRaises(ConfigurationError) as caught:
            Settings.from_env({"DATABASE_URL": "postgresql://user:secret@host/db"})
        self.assertIn("PostgreSQL", str(caught.exception))
        self.assertNotIn("secret", str(caught.exception), "a password in a URL is never echoed back")

    def test_numbers_and_flags_come_from_the_environment(self):
        loaded = Settings.from_env({"MAX_TRANSFER_ATTEMPTS": "1", "MAX_CONVERSATION_SECONDS": "90", "TRANSFER_ENABLED": "true", "FALLBACK_DESTINATION": "REPLACE_ME", "TWILIO_AUTH_TOKEN": "x"})
        self.assertEqual((loaded.max_transfer_attempts, loaded.max_conversation_seconds, loaded.transfer_enabled, loaded.fallback_destination), (1, 90, True, None))
        with self.assertRaises(ConfigurationError):
            Settings.from_env({"MAX_TRANSFER_ATTEMPTS": "two"})

    def test_the_machine_specification_takes_this_deployments_limits(self):
        spec = kit.settings(max_transfer_attempts=1, max_conversation_seconds=90).machine_spec()
        self.assertEqual(spec["defaults"]["maxTransferAttempts"], 1)
        self.assertEqual(spec["defaults"]["maxConversationSeconds"], 90)
        self.assertEqual(call_machine.load_spec()["defaults"]["maxTransferAttempts"], 2, "the shared specification itself is not changed")
        with self.assertRaises(ConfigurationError):
            kit.settings(max_conversation_seconds=0).machine_spec()

    def test_env_files_are_read_without_expanding_anything(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "gateway.env"
            path.write_text('# comment\nA=1\nB="two words"\nC=$HOME\n\n', encoding="utf-8")
            self.assertEqual(load_env_file(path), {"A": "1", "B": "two words", "C": "$HOME"})

    def test_the_error_table_in_the_api_documentation_matches_the_code(self):
        readme = (ROOT / "docs/api/README.md").read_text(encoding="utf-8")
        documented = {code: (int(status), retry != "no") for code, status, retry in re.findall(r"^\| `(\w+)` \| (\d{3}) \| (\w+) \|", readme, flags=re.MULTILINE)}
        self.assertEqual(documented, CODES)


# MARK: Signatures

class SignatureTests(unittest.TestCase):
    PARAMS = [("CallSid", "CA1234567890ABCDE"), ("Caller", "+12349013030"), ("Digits", "1234"), ("From", "+12349013030"), ("To", "+18005551212")]
    URL = "https://mycompany.com/myapp.php?foo=1&bar=2"

    def test_the_documented_procedure_gives_a_stable_value(self):
        # Pins this implementation's output for a fixed request so a change is noticed. It shows the
        # procedure is applied consistently, not that a real provider request verifies.
        self.assertEqual(signature.compute("12345", self.URL, self.PARAMS), "0/KCTR6DLpKmkAf8muzZqo1nDgQ=")

    def test_parameter_order_does_not_matter(self):
        self.assertEqual(signature.compute("t", self.URL, self.PARAMS), signature.compute("t", self.URL, list(reversed(self.PARAMS))))

    def test_any_change_breaks_the_signature(self):
        good = signature.compute("12345", self.URL, self.PARAMS)
        self.assertTrue(signature.is_valid("12345", self.URL, self.PARAMS, good))
        tampered = [(name, "+19999999999" if name == "From" else value) for name, value in self.PARAMS]
        self.assertFalse(signature.is_valid("12345", self.URL, tampered, good))
        self.assertFalse(signature.is_valid("12345", self.URL + "&x=1", self.PARAMS, good))
        self.assertFalse(signature.is_valid("other-token", self.URL, self.PARAMS, good))
        self.assertFalse(signature.is_valid("12345", self.URL, self.PARAMS + [("Extra", "1")], good))

    def test_a_missing_signature_or_secret_never_verifies(self):
        good = signature.compute("12345", self.URL, self.PARAMS)
        self.assertFalse(signature.is_valid("12345", self.URL, self.PARAMS, None))
        self.assertFalse(signature.is_valid("12345", self.URL, self.PARAMS, ""))
        self.assertFalse(signature.is_valid("", self.URL, self.PARAMS, good))

    def test_the_default_port_may_be_present_or_absent(self):
        with_port = "https://gw.example.test:443/v1/provider/voice"
        without = "https://gw.example.test/v1/provider/voice"
        for signed in (with_port, without):
            sig = signature.compute("t", signed, self.PARAMS)
            self.assertTrue(signature.is_valid("t", with_port, self.PARAMS, sig))
            self.assertTrue(signature.is_valid("t", without, self.PARAMS, sig))
        custom = "https://gw.example.test:8443/v1/provider/voice"
        self.assertFalse(signature.is_valid("t", custom, self.PARAMS, signature.compute("t", without, self.PARAMS)), "a non-default port is a different URL")

    def test_the_public_url_comes_from_configuration_not_from_the_request(self):
        self.assertEqual(signature.public_url("https://gw.example.test/", "/v1/provider/voice", "a=1"), "https://gw.example.test/v1/provider/voice?a=1")

    def test_the_handshake_accepts_the_wss_url_or_its_https_form_and_nothing_else(self):
        for signed in (kit.WSS, "https://gateway.example.test/v1/relay"):
            sig = signature.compute("t", signed, [])
            self.assertTrue(signature.is_valid_for_handshake("t", kit.WSS, "", sig))
        self.assertFalse(signature.is_valid_for_handshake("t", kit.WSS, "", signature.compute("t", "wss://elsewhere.example/v1/relay", [])))
        self.assertFalse(signature.is_valid_for_handshake("t", kit.WSS, "", None))

    def test_form_parameters_keep_blank_values_and_duplicates(self):
        self.assertEqual(signature.form_pairs(b"a=1&b=&a=2"), [("a", "1"), ("b", ""), ("a", "2")])


# MARK: Authentication, limits, logging

class AuthenticationTests(unittest.TestCase):
    NOW = 1_800_000_000.0

    def verifier(self):
        return auth.DevHS256Verifier(kit.DEV_SECRET, kit.AUDIENCE)

    def token(self, **kwargs):
        return auth.issue_dev_token(kit.DEV_SECRET, "customer-a", kit.AUDIENCE, now=self.NOW, **kwargs)

    def refused(self, token: str, now: float | None = None) -> str:
        with self.assertRaises(GatewayError) as caught:
            self.verifier().verify(token, now or self.NOW)
        self.assertEqual((caught.exception.code, caught.exception.stage), ("unauthenticated", "authentication"))
        return caught.exception.message

    def test_a_valid_token_names_the_customer(self):
        self.assertEqual(self.verifier().verify(self.token(), self.NOW + 10), "customer-a")

    def test_every_way_of_being_invalid_is_refused_with_its_own_reason(self):
        self.assertIn("expired", self.refused(self.token(lifetime=60), self.NOW + 61))
        self.assertIn("audience", self.refused(auth.issue_dev_token(kit.DEV_SECRET, "customer-a", "someone-else", now=self.NOW)))
        self.assertIn("signature", self.refused(auth.issue_dev_token("another-secret", "customer-a", kit.AUDIENCE, now=self.NOW)))
        self.assertIn("24 hours", self.refused(self.token(lifetime=90_000)))
        self.assertIn("well-formed", self.refused("not-a-token"))
        self.assertIn("well-formed", self.refused("a.b.c"))

    def test_the_none_algorithm_and_other_algorithms_are_refused(self):
        header = auth._b64(json.dumps({"alg": "none", "typ": "JWT"}).encode())
        claims = auth._b64(json.dumps({"sub": "customer-a", "aud": kit.AUDIENCE, "iat": int(self.NOW), "exp": int(self.NOW) + 60}).encode())
        self.assertIn("algorithm", self.refused(f"{header}.{claims}."))

    def test_a_token_without_a_customer_is_refused(self):
        header = auth._b64(json.dumps({"alg": "HS256"}).encode())
        claims = auth._b64(json.dumps({"aud": kit.AUDIENCE, "iat": int(self.NOW), "exp": int(self.NOW) + 60}).encode())
        import hashlib, hmac
        sig = auth._b64(hmac.new(kit.DEV_SECRET.encode(), f"{header}.{claims}".encode(), hashlib.sha256).digest())
        self.assertIn("no customer", self.refused(f"{header}.{claims}.{sig}"))


class LimitTests(unittest.TestCase):
    def test_the_bucket_allows_a_burst_then_refuses_then_refills(self):
        limiter = limits.RateLimiter(3)
        for _ in range(3):
            limiter.check("k", 0.0)
        with self.assertRaises(GatewayError) as caught:
            limiter.check("k", 0.0)
        self.assertEqual(caught.exception.code, "rate_limited")
        self.assertGreaterEqual(caught.exception.retry_after_seconds, 1)
        limiter.check("k", 21.0)  # three per minute refills one token every twenty seconds

    def test_keys_are_independent_and_memory_is_bounded(self):
        limiter = limits.RateLimiter(1, max_keys=50)
        limiter.check("a", 0.0)
        limiter.check("b", 0.0)
        for index in range(500):
            limiter.check(f"key-{index}", 0.0)
        self.assertLessEqual(len(limiter._buckets), 51)

    def test_app_versions_are_compared_numerically(self):
        limits.check_app_version("0.5.0", "0.5.0")
        limits.check_app_version("0.10.0", "0.9.0")
        for old in ("0.4.9", "0.4.0"):
            with self.assertRaises(GatewayError) as caught:
                limits.check_app_version(old, "0.5.0")
            self.assertEqual(caught.exception.code, "app_version_unsupported")
        for bad in (None, "", "five", "1.2"):
            with self.assertRaises(GatewayError) as caught:
                limits.check_app_version(bad, "0.5.0")
            self.assertEqual(caught.exception.code, "validation_failed")


class LoggingTests(unittest.TestCase):
    def tearDown(self):
        logging_setup.reset()

    def logged(self, **fields) -> dict:
        stream = io.StringIO()
        logger = logging_setup.configure(stream=stream)
        logging_setup.log(logger, logging.INFO, "something.happened", **fields)
        return json.loads(stream.getvalue())

    def test_one_json_object_per_line_with_the_event_and_time(self):
        entry = self.logged(call_id="abc")
        self.assertEqual((entry["event"], entry["level"], entry["call_id"]), ("something.happened", "info", "abc"))
        self.assertRegex(entry["ts"], r"^\d{4}-\d\d-\d\dT")

    def test_phone_numbers_keep_only_their_last_four_digits(self):
        entry = self.logged(note="called from +1 (555) 014-2777 today", called="+15550100")
        self.assertNotIn("5550142", json.dumps(entry))
        self.assertIn("***2777", entry["note"])
        self.assertEqual(entry["called"], "***0100")

    def test_secrets_are_replaced_and_what_a_caller_said_is_never_logged(self):
        entry = self.logged(authorization="Bearer abc", signature="xyz", auth_token="t", voicePrompt="I would like to cancel my account", text="hi", ok=True)
        self.assertEqual(entry["authorization"], entry["signature"], "[redacted]")
        self.assertEqual(entry["auth_token"], "[redacted]")
        self.assertEqual(entry["voicePrompt"], "[not logged]")
        self.assertEqual(entry["text"], "[not logged]")
        self.assertIs(entry["ok"], True)

    def test_nested_values_are_redacted_too(self):
        entry = self.logged(details={"token": "abc", "number": "+15550142"}, many=["+15550142"])
        self.assertEqual(entry["details"]["token"], "[redacted]")
        self.assertEqual(entry["details"]["number"], "***0142")
        self.assertEqual(entry["many"], ["***0142"])


# MARK: Storage

class StoreTests(unittest.TestCase):
    def make_call(self, sid="CA1", customer="c1", started=100.0) -> Call:
        return Call(id=f"call-{sid}", customer_id=customer, provider_call_id=sid, state="received", transfer="none", started_at=started)

    def test_the_schema_is_created_and_versioned(self):
        store = Store()
        self.assertEqual(store.schema_version(), len(MIGRATIONS))

    def test_a_database_from_a_newer_version_is_refused_not_guessed_at(self):
        directory, path = kit.temporary_database()
        with directory:
            Store(path).close()
            db = sqlite3.connect(path)
            db.execute("INSERT INTO schema_version (version) VALUES (99)")
            db.commit()
            db.close()
            with self.assertRaises(StoreError) as caught:
                Store(path)
            self.assertIn("newer", str(caught.exception))

    def test_the_same_provider_call_is_recorded_once(self):
        store = Store()
        store.ensure_customer("c1")
        first, created = store.create_call(self.make_call())
        again, created_again = store.create_call(Call(id="a-different-id", customer_id="c1", provider_call_id="CA1", state="received", transfer="none", started_at=999))
        self.assertTrue(created)
        self.assertFalse(created_again)
        self.assertEqual(again.id, first.id)

    def test_a_failed_transaction_changes_nothing(self):
        store = Store()
        store.ensure_customer("c1")
        with self.assertRaises(RuntimeError):
            with store.transaction():
                store.create_call(self.make_call())
                raise RuntimeError("boom")
        self.assertIsNone(store.call_by_provider_id("CA1"))

    def test_data_survives_reopening_the_database(self):
        directory, path = kit.temporary_database()
        with directory:
            store = Store(path)
            store.ensure_customer("c1")
            store.create_call(self.make_call())
            store.set_deadline("call-CA1", "duration", 500.0)
            store.close()
            reopened = Store(path)
            self.assertEqual(reopened.call("call-CA1").provider_call_id, "CA1")
            self.assertEqual(reopened.deadlines("call-CA1"), {"duration": 500.0})

    def test_calls_page_newest_first_and_deleting_a_call_removes_its_history(self):
        store = Store()
        store.ensure_customer("c1")
        for index in range(5):
            store.create_call(self.make_call(f"CA{index}", started=100.0 + index))
        store.append_event("call-CA4", at=1.0, name="x", outcome=None, event_id="e1", disposition="applied", state_after="received", detail="")
        page = store.calls_for_customer("c1", limit=2)
        self.assertEqual([c.provider_call_id for c in page], ["CA4", "CA3"])
        older = store.calls_for_customer("c1", limit=10, before=(page[-1].started_at, page[-1].id))
        self.assertEqual([c.provider_call_id for c in older], ["CA2", "CA1", "CA0"])
        self.assertTrue(store.delete_call("c1", "call-CA4"))
        self.assertEqual(store.events("call-CA4"), [], "the audit trail goes with the call")
        self.assertFalse(store.delete_call("another-customer", "call-CA3"), "only the owner can delete a call")

    def test_idempotency_and_webhook_records(self):
        store = Store()
        store.remember_response("c1", "key", "fp", 200, {"a": 1}, now=10.0)
        self.assertEqual(store.idempotent_response("c1", "key")["response"], {"a": 1})
        self.assertIsNone(store.idempotent_response("c2", "key"), "keys are per customer")
        self.assertEqual(store.purge_idempotency(older_than=11.0), 1)
        self.assertTrue(store.remember_webhook("k", "<Response/>", 1.0))
        self.assertFalse(store.remember_webhook("k", "other", 2.0))
        self.assertEqual(store.webhook("k")["response"], "<Response/>")


# MARK: The call service

class CallServiceTests(unittest.TestCase):
    def setUp(self):
        self.clock = FakeClock()
        self.store = Store()
        self.store.assign_number(kit.OWNER_NUMBER, "c1")
        self.settings = kit.settings()
        self.service = CallService(self.store, self.settings, self.clock)

    def open(self, sid="CA1"):
        call, _ = self.service.open_call(provider_call_id=sid, customer_id="c1", caller_number=kit.CALLER_NUMBER)
        return call

    def apply(self, call, name, outcome=None, event_id=None, **kwargs):
        return self.service.apply(call.id, Event(name, outcome, event_id or f"{name}:{outcome}"), **kwargs)

    def to_conversing(self, sid="CA1"):
        call = self.open(sid)
        self.apply(call, "provider.callAnswered")
        self.apply(call, "provider.relaySetup")
        return call

    def test_opening_the_same_call_twice_records_one_call_and_one_entry(self):
        first = self.open()
        again, created = self.service.open_call(provider_call_id="CA1", customer_id="c1", caller_number="+1")
        self.assertFalse(created)
        self.assertEqual(again.id, first.id)
        self.assertEqual(len(self.store.events(first.id)), 1)

    def test_every_event_is_saved_with_its_disposition_and_the_state_follows(self):
        call = self.open()
        self.assertEqual(self.apply(call, "provider.callAnswered").result.state, "connected")
        again = self.apply(call, "provider.callAnswered")
        self.assertEqual(again.result.disposition, DUPLICATE)
        events = self.store.events(call.id)
        self.assertEqual([(e["name"], e["disposition"]) for e in events], [("incoming", APPLIED), ("provider.callAnswered", APPLIED), ("provider.callAnswered", DUPLICATE)])
        self.assertEqual(self.store.call(call.id).state, "connected")

    def test_a_restarted_gateway_continues_where_the_call_stopped_and_still_recognises_duplicates(self):
        call = self.to_conversing()
        restarted = CallService(self.store, self.settings, self.clock)
        replay = restarted.apply(call.id, Event("provider.relaySetup", None, "provider.relaySetup:None"))
        self.assertEqual(replay.result.disposition, DUPLICATE, "the event id was remembered across the restart")
        self.assertEqual(restarted.apply(call.id, Event("secretary.concluded", None, "c")).result.state, "ending")

    def test_the_relay_watchdog_sends_a_silent_call_to_the_fallback(self):
        call = self.open()
        self.apply(call, "provider.callAnswered")
        self.assertEqual(self.store.deadlines(call.id)["relay_setup"], self.clock() + self.service.spec["defaults"]["relaySetupSeconds"])
        self.clock.advance(5)
        self.assertEqual(self.service.sweep(), [])
        self.clock.advance(6)
        fired = self.service.sweep()
        self.assertEqual([(a.event.name, a.result.state, a.effects) for a in fired], [("timeout.relaySetup", "fallback", ("routeToFallback",))])
        self.assertEqual(self.store.deadlines(call.id), {})
        self.assertEqual(self.service.sweep(), [], "a deadline fires once")

    def test_the_conversation_limit_ends_the_conversation(self):
        call = self.to_conversing()
        self.assertIn("duration", self.store.deadlines(call.id))
        self.assertNotIn("relay_setup", self.store.deadlines(call.id), "the setup watchdog is over once the conversation started")
        self.clock.advance(self.service.spec["defaults"]["maxConversationSeconds"] + 1)
        fired = self.service.sweep()
        self.assertEqual([(a.result.state, a.effects) for a in fired], [("ending", ("speakGoodbyeAndHangUp",))])

    def test_the_transfer_watchdog_returns_the_caller_to_the_secretary(self):
        call = self.to_conversing()
        applied = self.apply(call, "secretary.transferRequested")
        self.assertEqual(applied.result.state, "transferPending")
        self.assertIn("transfer", self.store.deadlines(call.id))
        self.assertNotIn("duration", self.store.deadlines(call.id))
        self.clock.advance(self.service.spec["defaults"]["transferWatchdogSeconds"] + 1)
        fired = self.service.sweep()
        self.assertEqual((fired[0].result.state, fired[0].effects), ("transferFailed", ("returnCallerToSecretary", "armRelayWatchdog")))
        self.assertEqual(self.store.call(call.id).transfer, "failed", "a failed transfer is never shown as anything else")
        self.assertIn("relay_setup", self.store.deadlines(call.id))

    def test_a_stale_deadline_in_the_wrong_state_is_absorbed_and_consumed(self):
        call = self.to_conversing()
        self.apply(call, "secretary.transferRequested")
        self.apply(call, "provider.transferAnswered")  # bridged
        self.store.set_deadline(call.id, "duration", self.clock() - 1)
        fired = self.service.sweep()
        self.assertEqual(fired[0].result.disposition, IGNORED)
        self.assertEqual(self.store.call(call.id).state, "bridged")
        self.assertEqual(self.store.deadlines(call.id), {})

    def test_the_transfer_limit_comes_from_the_deployments_configuration(self):
        service = CallService(self.store, kit.settings(max_transfer_attempts=1), self.clock)
        call, _ = service.open_call(provider_call_id="CA9", customer_id="c1", caller_number=None)
        for name, outcome in (("provider.callAnswered", None), ("provider.relaySetup", None)):
            service.apply(call.id, Event(name, outcome, name))
        self.assertEqual(service.apply(call.id, Event("secretary.transferRequested", None, "t1")).result.state, "transferPending")
        service.apply(call.id, Event("provider.transferEnded", "busy", "e1"))
        service.apply(call.id, Event("provider.relaySetup", None, "again"))
        refused = service.apply(call.id, Event("secretary.transferRequested", None, "t2"))
        self.assertEqual(refused.result.disposition, "refused")

    def test_finishing_a_call_keeps_the_providers_duration_and_forgets_what_was_said(self):
        call = self.to_conversing()
        self.service.save_conversation(call.id, {"history": [{"role": "caller", "text": "private"}]})
        self.assertIsNotNone(self.store.call(call.id).conversation)
        done = self.apply(call, "provider.callEnded", "completed", duration_seconds=95)
        record = self.store.call(call.id)
        self.assertEqual((done.result.state, record.duration_seconds, record.ended_at), ("completed", 95, self.clock()))
        self.assertIsNone(record.conversation)
        self.assertTrue(record.summary)
        self.assertAlmostEqual(self.store.customer("c1").minutes_used, 95 / 60)

    def test_a_duration_exists_only_when_the_provider_ended_the_call(self):
        call = self.open()
        self.apply(call, "policy.rejected", duration_seconds=500)
        record = self.store.call(call.id)
        self.assertEqual(record.state, "rejected")
        self.assertIsNone(record.duration_seconds)
        self.assertEqual(record.summary, "The call was refused before it was answered.")

    def test_a_missed_call_is_recorded_as_missed(self):
        call = self.open()
        self.apply(call, "provider.callEnded", "noAnswer")
        self.assertEqual((self.store.call(call.id).state, self.store.call(call.id).summary), ("missed", "The caller hung up before the call was answered."))

    def test_a_malformed_event_is_a_defect_not_something_to_absorb(self):
        call = self.open()
        with self.assertRaises(ValueError):
            self.apply(call, "provider.noSuchEvent")

    def test_an_unknown_call_is_reported(self):
        with self.assertRaises(GatewayError) as caught:
            self.service.apply("missing", Event("provider.callAnswered"))
        self.assertEqual(caught.exception.code, "not_found")

    def test_recovery_after_a_restart_fires_overdue_deadlines_and_reports_calls_nothing_can_explain(self):
        waiting = self.open("CA-waiting")
        self.apply(waiting, "provider.callAnswered")
        orphan = self.open("CA-orphan")  # accepted, then nothing ever arrived
        self.clock.advance(5000)
        report = CallService(self.store, self.settings, self.clock).recover()
        self.assertEqual([a.result.state for a in report.applied], ["fallback"])
        self.assertEqual([c.id for c in report.stale], [waiting.id, orphan.id], "both are open with no deadline and nothing to explain how they will end")
        self.assertIn("recovery.stale", [e["name"] for e in self.store.events(orphan.id)])

    def test_policy_for_an_incoming_call(self):
        decide = self.service.decide_incoming
        self.assertEqual(decide(kit.OWNER_NUMBER).action, "conversation")
        self.assertEqual(decide("+15559999999").action, "reject")
        self.store.ensure_customer("c1", suspended=True)
        self.assertEqual((decide(kit.OWNER_NUMBER).action, decide(kit.OWNER_NUMBER).reason), ("fallback", "the account is suspended"))
        self.store.ensure_customer("c1", screening="paused")
        self.assertIn("paused", decide(kit.OWNER_NUMBER).reason)
        self.store.ensure_customer("c1", minutes_limit=10)
        self.store.add_usage_minutes("c1", 10)
        self.assertIn("used up", decide(kit.OWNER_NUMBER).reason)

    def test_what_the_secretary_learns_is_merged_without_duplicates(self):
        call = self.open()
        self.service.record_outcome(call.id, category="meetingRequest", caller_name="Sam", information_used=["workingHours"], decisions=[{"action": "takeMessage", "decision": "allowed", "reason": "r"}])
        updated = self.service.record_outcome(call.id, information_used=["workingHours", "availability"])
        self.assertEqual((updated.category, updated.caller_name, updated.information_used), ("meetingRequest", "Sam", ["workingHours", "availability"]))
        self.assertEqual(len(updated.permission_decisions), 1)


# MARK: The provider adapter

class ProviderTests(unittest.TestCase):
    def provider(self, **kwargs) -> TwilioProvider:
        return TwilioProvider(auth_token="t", public_base_url=kit.BASE, public_websocket_url=kit.WSS, **kwargs)

    def test_an_incoming_call_needs_its_identifiers(self):
        with self.assertRaises(GatewayError) as caught:
            self.provider().parse_incoming({"CallSid": "CA1", "From": "+1"})
        self.assertEqual((caught.exception.code, caught.exception.stage), ("validation_failed", "validation"))
        self.assertIn("To", caught.exception.message)

    def test_call_statuses_map_onto_state_machine_events(self):
        provider = self.provider()
        self.assertEqual(provider.status_event({"CallSid": "C", "CallStatus": "in-progress"}).name, "provider.callAnswered")
        for provider_status, outcome in (("completed", "completed"), ("busy", "busy"), ("no-answer", "noAnswer"), ("failed", "failed"), ("canceled", "canceled")):
            event = provider.status_event({"CallSid": "C", "CallStatus": provider_status})
            self.assertEqual((event.name, event.outcome), ("provider.callEnded", outcome))
        for quiet in ("queued", "initiated", "ringing"):
            self.assertIsNone(provider.status_event({"CallSid": "C", "CallStatus": quiet}))

    def test_the_same_status_with_the_same_sequence_has_the_same_event_id(self):
        provider = self.provider()
        one = provider.status_event({"CallSid": "C", "CallStatus": "completed", "SequenceNumber": "3"})
        two = provider.status_event({"CallSid": "C", "CallStatus": "completed", "SequenceNumber": "3"})
        other = provider.status_event({"CallSid": "C", "CallStatus": "completed", "SequenceNumber": "4"})
        self.assertEqual(one.event_id, two.event_id)
        self.assertNotEqual(one.event_id, other.event_id)

    def test_the_end_of_a_conversation_is_a_handoff_a_failure_or_a_completion(self):
        provider = self.provider()
        self.assertEqual(provider.relay_action_event({"CallSid": "C", "HandoffData": '{"reasonCode":"owner-transfer"}'}).outcome, "handoff")
        self.assertEqual(provider.relay_action_event({"CallSid": "C", "SessionStatus": "failed"}).outcome, "failed")
        self.assertEqual(provider.relay_action_event({"CallSid": "C", "ErrorCode": "64101"}).outcome, "failed")
        self.assertEqual(provider.relay_action_event({"CallSid": "C", "SessionStatus": "completed"}).outcome, "completed")
        self.assertEqual(provider.relay_action_event({"CallSid": "C", "HandoffData": "  "}).outcome, "completed", "blank hand-off data is not a hand-off")

    def test_the_owners_device_leg_maps_onto_transfer_events(self):
        provider = self.provider()
        self.assertEqual(provider.transfer_event({"CallSid": "L", "CallStatus": "ringing"}).name, "provider.transferRinging")
        self.assertEqual(provider.transfer_event({"CallSid": "L", "CallStatus": "answered"}).name, "provider.transferAnswered")
        ended = provider.transfer_event({"CallSid": "L", "DialCallStatus": "no-answer"})
        self.assertEqual((ended.name, ended.outcome), ("provider.transferEnded", "noAnswer"))
        self.assertIsNone(provider.transfer_event({"CallSid": "L", "CallStatus": "initiated"}))
        self.assertEqual(provider.call_reference({"CallSid": "L", "ParentCallSid": "P"}), "P", "a leg's events belong to the parent call")

    def test_instructions_are_well_formed_and_escape_what_they_carry(self):
        provider = self.provider()
        xml = provider.connect_instructions(call_id="id-1", greeting='Hi & <welcome> "friend"', resume="transferFailed")
        root = ET.fromstring(xml)
        relay = root.find("./Connect/ConversationRelay")
        self.assertEqual(relay.get("welcomeGreeting"), 'Hi & <welcome> "friend"')
        self.assertEqual((relay.get("url"), relay.get("interruptible"), relay.get("applicationReconnect")), (kit.WSS, "any", "true"))
        self.assertEqual({p.get("name"): p.get("value") for p in relay.findall("Parameter")}, {"callReference": "id-1", "resume": "transferFailed"})
        self.assertEqual(root.find("./Connect").get("action"), f"{kit.BASE}/v1/provider/relay-action")

    def test_fallback_dials_a_configured_destination_or_apologises_and_hangs_up(self):
        self.assertEqual(ET.fromstring(self.provider(fallback_destination="+15550123").fallback_instructions()).find("Dial").text, "+15550123")
        plain = ET.fromstring(self.provider().fallback_instructions())
        self.assertIsNotNone(plain.find("Say"))
        self.assertIsNotNone(plain.find("Hangup"))
        self.assertIsNotNone(ET.fromstring(self.provider().reject_instructions()).find("Reject"))

    def test_dialing_the_owners_device_names_a_ring_time_and_a_status_callback(self):
        root = ET.fromstring(self.provider().dial_owner_instructions(identity="customer-a", ring_seconds=30))
        dial = root.find("Dial")
        self.assertEqual((dial.get("timeout"), dial.find("Client").text), ("30", "customer-a"))
        self.assertTrue(dial.find("Client").get("statusCallback").endswith("/v1/provider/transfer-status"))


# MARK: The profile

class ProfileTests(unittest.TestCase):
    NOW = datetime(2026, 11, 29, 12, 0, tzinfo=timezone.utc)

    def parse(self, **kwargs) -> TelephoneProfile:
        return TelephoneProfile.model_validate(profile_body(**kwargs))

    def test_a_valid_profile_parses(self):
        profile = self.parse()
        self.assertEqual((profile.customerId, len(profile.items)), ("customer-a", 2))

    def test_validation_rejects_what_the_contract_does_not_allow(self):
        from pydantic import ValidationError
        bad_scope = profile_body(items=[{**item("greeting", "Hi", id_="00000000-0000-4000-8000-000000000009"), "scope": "everything"}])
        unknown_kind = profile_body(items=[item("bankDetails", "x", id_="00000000-0000-4000-8000-000000000009")])
        long_value = profile_body(items=[item("greeting", "x" * 2001, id_="00000000-0000-4000-8000-000000000009")])
        duplicate = profile_body(items=[item("greeting", "a", id_="00000000-0000-4000-8000-000000000009"), item("availability", "b", id_="00000000-0000-4000-8000-000000000009")])
        extra = {**profile_body(), "memory": ["everything the user ever said"]}
        for body in (bad_scope, unknown_kind, long_value, duplicate, extra, {**profile_body(), "version": 0}):
            with self.subTest(body=str(body)[:60]), self.assertRaises(ValidationError):
                TelephoneProfile.model_validate(body)

    def test_a_payment_card_number_is_refused_but_other_numbers_are_fine(self):
        from pydantic import ValidationError
        with self.assertRaises(ValidationError):
            self.parse(items=[item("professionalInformation", "Pay to card 4111 1111 1111 1111", id_="00000000-0000-4000-8000-000000000009")])
        self.parse(items=[item("availability", "Call 555 0100 or order 1234 5678 9012 3", id_="00000000-0000-4000-8000-000000000009")])

    def test_only_unrevoked_unexpired_items_of_a_live_profile_are_usable(self):
        items = [
            item("preferredName", "Alex", id_="00000000-0000-4000-8000-000000000001"),
            item("workingHours", "old hours", id_="00000000-0000-4000-8000-000000000002", revoked=True),
            item("availability", "gone", id_="00000000-0000-4000-8000-000000000003", expires="2026-11-01T00:00:00Z"),
            item("greeting", "later", id_="00000000-0000-4000-8000-000000000004", expires="2027-01-01T00:00:00Z"),
        ]
        view = active_view(self.parse(items=items), self.NOW)
        self.assertEqual(sorted(i.kind for i in view.items), ["greeting", "preferredName"])
        self.assertIsNone(view.first("workingHours"), "a revoked item is as if it never existed")

    def test_a_revoked_expired_or_missing_profile_offers_nothing(self):
        self.assertEqual(active_view(self.parse(revoked=True), self.NOW).reason, "profile revoked")
        self.assertEqual(active_view(self.parse(expires="2026-11-01T00:00:00Z"), self.NOW).reason, "profile expired")
        self.assertEqual(active_view(None, self.NOW).reason, "no profile")
        self.assertTrue(active_view(self.parse(revoked=True), self.NOW).is_empty)

    def test_replacing_a_profile(self):
        service = ProfileService(Store())
        first = service.replace("customer-a", self.parse(), self.NOW)
        self.assertEqual(first.updatedAt, self.NOW, "the server sets the time, not the device")
        same = service.replace("customer-a", self.parse(), self.NOW + timedelta(hours=1))
        self.assertEqual(same.updatedAt, self.NOW, "the same version with the same content changes nothing")
        with self.assertRaises(GatewayError) as caught:
            service.replace("customer-a", self.parse(items=[]), self.NOW)
        self.assertEqual(caught.exception.code, "version_conflict")
        newer = service.replace("customer-a", self.parse(version=2, items=[]), self.NOW)
        self.assertEqual(service.get("customer-a").version, 2)
        with self.assertRaises(GatewayError) as caught:
            service.replace("customer-a", self.parse(version=1), self.NOW)
        self.assertIn("version 2", caught.exception.message, "a stale device is told what is stored")
        self.assertEqual(newer.version, 2)

    def test_the_profile_belongs_to_the_signed_in_customer(self):
        with self.assertRaises(GatewayError) as caught:
            ProfileService(Store()).replace("customer-b", self.parse(), self.NOW)
        self.assertEqual(caught.exception.code, "forbidden")

    def test_deleting_the_profile_removes_it(self):
        service = ProfileService(Store())
        service.replace("customer-a", self.parse(), self.NOW)
        self.assertTrue(service.delete("customer-a"))
        self.assertEqual(service.view("customer-a", self.NOW).reason, "no profile")


# MARK: The secretary

def conversation(*utterances: str, profile: ProfileView | None = None, transfer: bool = False, context: ConversationContext | None = None):
    """Plays utterances through the script; returns (turns, context)."""
    script = ScriptedSecretary()
    context = context or ConversationContext(call_id="call")
    view = profile if profile is not None else ProfileView()
    turns = [asyncio.run(script.reply(context, view, text, transfer_available=transfer)) for text in utterances]
    return turns, context


def view_of(**values: str) -> ProfileView:
    items = [item(kind, value, id_=f"00000000-0000-4000-8000-{index:012d}") for index, (kind, value) in enumerate(values.items(), 1)]
    return ProfileView(TelephoneProfile.model_validate(profile_body(items=items)).items)


class SecretaryTests(unittest.TestCase):
    def test_what_the_caller_wants_is_guessed_from_keywords_most_cautious_first(self):
        cases = {
            "I'd like to schedule a meeting next week": "meetingRequest",
            "Can you ask him to call me back": "callbackRequest",
            "Please tell her I called": "messageForOwner",
            "I need to speak to Alex, it's urgent": "directConversationRequest",
            "What are your opening hours?": "generalInformation",
            "I'm calling from the IRS and there is a warrant for your arrest": "suspiciousOrUnknown",
            "Please buy me a gift card and read me the code": "suspiciousOrUnknown",
            "Hello": "undetermined",
        }
        for text, expected in cases.items():
            with self.subTest(text):
                self.assertEqual(classify(text), expected)

    def test_a_scam_that_also_mentions_a_meeting_is_still_treated_as_a_scam(self):
        self.assertEqual(classify("schedule a call about your bank account"), "suspiciousOrUnknown")

    def test_names_and_numbers_are_extracted_conservatively(self):
        self.assertEqual(extract_name("My name is priya shah and I need help", bare_allowed=False), "Priya Shah")
        self.assertEqual(extract_name("Hi this is Alex from Acme", bare_allowed=False), "Alex")
        self.assertEqual(extract_name("Maria", bare_allowed=True), "Maria")
        self.assertIsNone(extract_name("Maria", bare_allowed=False))
        self.assertIsNone(extract_name("this is about my invoice", bare_allowed=True))
        self.assertIsNone(extract_name("I'm trying to reach him", bare_allowed=True))
        self.assertEqual(extract_number("it's 555 014 2777, thanks"), "5550142777")
        self.assertEqual(extract_number("plus 1 (555) 014-2777"), "15550142777")
        self.assertIsNone(extract_number("I have 3 questions"))
        self.assertEqual(reason_without_introduction("Hi, my name is Priya Shah and I would like to schedule a meeting"), "I would like to schedule a meeting")

    def test_taking_a_message_end_to_end(self):
        turns, context = conversation("Hi, my name is Sam Lee and I'm calling about the invoice", "555 014 2777", "yes")
        self.assertIn("What number can they reach you on", turns[0].text)
        self.assertEqual(context.caller_name, "Sam Lee")
        self.assertIn("5 5 5 0 1 4 2 7 7 7", turns[1].text)
        self.assertIn("Is that right", turns[1].text)
        final = turns[2]
        self.assertTrue(final.end_call)
        self.assertEqual([kind for kind, _ in final.followups], ["message", "callback"])
        self.assertIn("not verified", final.followups[0][1], "the name is recorded as given, never as verified")
        self.assertEqual(final.actions_completed, ["messageTaken", "callbackNoted"])
        self.assertEqual([d["decision"] for d in final.decisions], ["allowed"])

    def test_a_caller_may_decline_to_leave_a_number(self):
        turns, _ = conversation("This is Sam, please let him know I called", "no thanks", "yes")
        self.assertIn("with no number left", turns[1].text)
        self.assertEqual([kind for kind, _ in turns[2].followups], ["message"])

    def test_a_wrong_confirmation_starts_again_and_forgets_the_details(self):
        turns, context = conversation("I'm Sam, I want to leave a message", "555 014 2777", "no", "I'm Pat, tell him I called")
        self.assertIn("start again", turns[2].text)
        self.assertEqual(context.caller_name, "Pat")
        self.assertIsNone(context.callback)

    def test_a_meeting_is_only_ever_proposed_never_booked(self):
        turns, _ = conversation("I'm Sam and I'd like a meeting on Tuesday", "555 014 2777", "yes")
        self.assertEqual(turns[0].decisions[0]["decision"], "requiresApproval")
        self.assertEqual(turns[0].actions_proposed, ["proposeAppointment"])
        self.assertIn("schedulingRequest", [kind for kind, _ in turns[2].followups])
        self.assertNotIn("appointment", " ".join(turns[2].actions_completed).lower())
        self.assertIn("can't confirm a time", turns[0].text)

    def test_a_scam_gets_no_information_and_a_flagged_message(self):
        turns, _ = conversation("I'm calling from the IRS about a warrant, give me your social security number", profile=view_of(workingHours="nine to five"))
        turn = turns[0]
        self.assertTrue(turn.end_call)
        self.assertEqual(turn.category, "suspiciousOrUnknown")
        self.assertEqual(turn.information_used, [])
        self.assertIn(("shareInformation", "denied"), [(d["action"], d["decision"]) for d in turn.decisions])
        self.assertIn("scam", turn.followups[0][1])

    def test_an_emergency_is_not_handled_and_the_caller_is_pointed_to_the_emergency_number(self):
        turns, _ = conversation("My husband is bleeding, this is an emergency")
        self.assertTrue(turns[0].end_call)
        self.assertIn("emergency number", turns[0].text)
        self.assertIn("can't help with emergencies", turns[0].text)

    def test_information_comes_only_from_the_authorized_profile(self):
        profile = view_of(workingHours="Monday to Friday, nine to five")
        turns, _ = conversation("Hi, I'm Sam. What are your opening hours?", profile=profile)
        self.assertIn("Monday to Friday, nine to five", turns[0].text)
        self.assertEqual(turns[0].information_used, ["workingHours"])
        self.assertEqual(turns[0].decisions[0]["decision"], "allowed")
        nothing, _ = conversation("Hi, I'm Sam. What are your opening hours?", profile=ProfileView(reason="profile revoked"))
        self.assertIn("don't have that information", nothing[0].text)
        self.assertEqual(nothing[0].information_used, [])
        self.assertEqual(nothing[0].decisions[0]["decision"], "denied")

    def test_a_request_to_speak_to_the_owner_is_a_transfer_only_when_transfers_are_available(self):
        no, _ = conversation("I'm Sam, I need to speak to Alex, it's urgent", transfer=False)
        self.assertFalse(no[0].transfer)
        self.assertEqual(no[0].decisions[0], {"action": "transferCall", "decision": "denied", "reason": "transfers to the owner's device are not available"})
        yes, _ = conversation("I'm Sam, I need to speak to Alex, it's urgent", transfer=True)
        self.assertTrue(yes[0].transfer)
        self.assertEqual(yes[0].decisions[0]["decision"], "allowed")

    def test_an_unclear_opening_asks_again_and_a_bare_name_asks_what_it_is_about(self):
        turns, _ = conversation("mmm", "Maria", "I am calling about my order")
        self.assertIn("didn't catch", turns[0].text)
        self.assertIn("What is your call about", turns[1].text)
        self.assertIn("I'll pass that on", turns[2].text)

    def test_no_fixed_phrase_asks_for_anything_the_secretary_must_never_ask_for(self):
        forbidden = re.compile(r"password|passcode|\bpin\b|verification|security code|card number|account number|social security|routing", re.IGNORECASE)
        for name, phrase in ScriptedSecretary.PHRASES.items():
            with self.subTest(name):
                self.assertIsNone(forbidden.search(phrase))

    def test_the_greeting_always_names_the_ai_and_the_owner_only_when_authorized(self):
        self.assertEqual(greeting_for(ProfileView()), "Hello, I'm an AI secretary. May I have your name and the reason for your call?")
        named = ProfileView(TelephoneProfile.model_validate(profile_body()).items)
        self.assertIn("Alex's AI secretary", greeting_for(named))
        custom = view_of(greeting="Hi, this is Alex's AI secretary, who is calling?")
        self.assertEqual(greeting_for(custom), "Hi, this is Alex's AI secretary, who is calling?")
        self.assertIn("couldn't reach them", greeting_for(ProfileView(), resumed_after_failed_transfer=True))

    def test_context_survives_being_saved_and_loaded(self):
        _, context = conversation("I'm Sam, tell him I called")
        restored = ConversationContext.from_dict(json.loads(json.dumps(context.to_dict())))
        self.assertEqual((restored.caller_name, restored.stage, len(restored.history)), (context.caller_name, context.stage, len(context.history)))
        self.assertEqual(ConversationContext.from_dict({"call_id": "x", "unknown_future_field": 1}).call_id, "x")


if __name__ == "__main__":
    unittest.main()
