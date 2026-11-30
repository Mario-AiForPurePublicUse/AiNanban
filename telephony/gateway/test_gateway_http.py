"""Acceptance tests for the running gateway: the provider's webhooks, the real-time conversation, the
customer endpoints, restarts, and agreement with docs/api/openapi.json.

A simulated provider plays every call with a made-up signing secret through an in-process test
client. This shows the gateway's logic is consistent and its failures are reported honestly. It is not
evidence of how a real telephone provider, carrier or caller behaves; no real call has been made.
"""

from __future__ import annotations

import io
import json
import logging
import time
import unittest
import xml.etree.ElementTree as ET
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlencode

import gateway_testkit as kit  # skips this module when the gateway's dependencies are not installed
from gateway_testkit import CALLER_NUMBER, OWNER_NUMBER, Harness, item, profile_body

from starlette.websockets import WebSocketDisconnect

from ainanban_gateway import logging_setup, signature
from ainanban_gateway.secretary import ConversationContext, ScriptedSecretary

ROOT = Path(__file__).resolve().parents[2]
API = json.loads((ROOT / "docs/api/openapi.json").read_text(encoding="utf-8"))


def xml(response) -> ET.Element:
    return ET.fromstring(response.text)


def error(response) -> dict:
    body = response.json()
    assert set(body) == {"error"}, body
    return body["error"]


# MARK: Operations

class OperationsTests(unittest.TestCase):
    def test_health_needs_no_credentials_and_reveals_no_customer_data(self):
        with Harness() as gateway:
            body = gateway.client.get("/v1/health").json()
        self.assertEqual(body, {"status": "ok", "apiVersion": "0.2.0", "minimumAppVersion": "0.5.0"})

    def test_readiness_names_what_it_checked(self):
        with Harness() as gateway:
            response = gateway.client.get("/v1/ready")
        self.assertEqual(response.status_code, 200)
        checks = response.json()["checks"]
        self.assertEqual(checks["database"], "schema 1")
        self.assertEqual((checks["providerSigningSecret"], checks["customerVerifier"]), ("set", "available"))
        self.assertIn("deadlines fired", checks["recovery"])

    def test_a_failing_database_is_reported_by_health_and_readiness_with_its_own_message(self):
        from ainanban_gateway.store import StoreError

        with Harness() as gateway:
            def broken():
                raise StoreError("disk I/O error")
            gateway.store.ping = broken
            self.assertEqual(gateway.client.get("/v1/health").json()["status"], "down")
            response = gateway.client.get("/v1/ready")
        self.assertEqual(response.status_code, 503)
        failure = error(response)
        self.assertEqual((failure["code"], failure["stage"], failure["retryable"]), ("not_ready", "readiness", True))
        self.assertIn("disk I/O error", failure["message"])

    def test_every_response_carries_a_request_id_and_errors_repeat_it(self):
        with Harness() as gateway:
            generated = gateway.client.get("/v1/health")
            supplied = gateway.client.get("/v1/nothing", headers={"X-Request-ID": "request-12345678"})
            invalid = gateway.client.get("/v1/nothing", headers={"X-Request-ID": "bad id with spaces"})
        self.assertRegex(generated.headers["X-Request-ID"], r"^[0-9a-f-]{36}$")
        self.assertEqual(supplied.headers["X-Request-ID"], "request-12345678")
        self.assertEqual(error(supplied)["requestId"], "request-12345678")
        self.assertNotEqual(invalid.headers["X-Request-ID"], "bad id with spaces")

    def test_unknown_routes_and_methods_use_the_error_envelope(self):
        with Harness() as gateway:
            missing = gateway.client.get("/v1/voip/access-token")
            wrong_method = gateway.client.put("/v1/health")
        self.assertEqual((missing.status_code, error(missing)["code"]), (404, "not_found"))
        self.assertEqual(wrong_method.status_code, 405)
        self.assertEqual(error(wrong_method)["code"], "validation_failed")

    def test_an_unexpected_fault_is_reported_by_type_and_never_by_content(self):
        with Harness() as gateway:
            def explode(called):
                raise RuntimeError("secret caller data +15550142")
            gateway.service.decide_incoming = explode
            response = gateway.incoming()
        failure = error(response)
        self.assertEqual((response.status_code, failure["code"], failure["stage"]), (500, "internal_error", "application"))
        self.assertIn("RuntimeError", failure["message"])
        self.assertNotIn("secret", response.text)
        self.assertNotIn("5550142", response.text)

    def test_oversized_bodies_are_refused(self):
        with Harness(max_body_bytes=200) as gateway:
            declared = gateway.client.post("/v1/provider/voice", content=b"x" * 500, headers=kit.FORM)
            chunked = gateway.client.post("/v1/provider/voice", content=iter([b"a=" + b"x" * 300]), headers=kit.FORM)
        for response in (declared, chunked):
            self.assertEqual((response.status_code, error(response)["code"]), (413, "payload_too_large"))


# MARK: Trust

class WebhookTrustTests(unittest.TestCase):
    PARAMS = {"CallSid": "CA1", "From": CALLER_NUMBER, "To": OWNER_NUMBER}

    def post(self, gateway, params=None, *, signature_value: str | None, path="/v1/provider/voice"):
        body = urlencode(params or self.PARAMS)
        headers = dict(kit.FORM)
        if signature_value is not None:
            headers["X-Twilio-Signature"] = signature_value
        return gateway.client.post(path, content=body, headers=headers)

    def sign(self, params=None, *, token=kit.PROVIDER_TOKEN, url=kit.BASE + "/v1/provider/voice"):
        return signature.compute(token, url, list((params or self.PARAMS).items()))

    def test_a_correctly_signed_request_is_accepted(self):
        with Harness() as gateway:
            response = self.post(gateway, signature_value=self.sign())
        self.assertEqual(response.status_code, 200)

    def test_an_unsigned_or_wrongly_signed_request_is_refused_before_anything_is_stored(self):
        with Harness() as gateway:
            attempts = {
                "no header": self.post(gateway, signature_value=None),
                "empty": self.post(gateway, signature_value=""),
                "garbage": self.post(gateway, signature_value="AAAA"),
                "wrong secret": self.post(gateway, signature_value=self.sign(token="someone-elses-token")),
                "another endpoint's signature": self.post(gateway, signature_value=self.sign(url=kit.BASE + "/v1/provider/call-status")),
                "another host": self.post(gateway, signature_value=self.sign(url="https://evil.example.test/v1/provider/voice")),
            }
            for name, response in attempts.items():
                with self.subTest(name):
                    failure = error(response)
                    self.assertEqual((response.status_code, failure["code"], failure["stage"]), (403, "signature_invalid", "authentication"))
            self.assertIsNone(gateway.call("CA1"), "a refused request leaves no trace in the call records")

    def test_changing_a_parameter_after_signing_breaks_the_signature(self):
        with Harness() as gateway:
            good = self.sign()
            forged = {**self.PARAMS, "From": "+15559999999"}
            self.assertEqual(self.post(gateway, forged, signature_value=good).status_code, 403)
            extra = {**self.PARAMS, "Injected": "1"}
            self.assertEqual(self.post(gateway, extra, signature_value=good).status_code, 403)

    def test_the_url_is_the_configured_public_one_whatever_the_proxy_or_client_says(self):
        with Harness() as gateway:
            # A proxy that rewrites Host and forwards its own scheme does not change what was signed.
            proxied = {"Host": "internal-service:8080", "X-Forwarded-Host": "evil.example", "X-Forwarded-Proto": "http"}
            body = urlencode(self.PARAMS)
            good = gateway.client.post("/v1/provider/voice", content=body, headers={**kit.FORM, **proxied, "X-Twilio-Signature": self.sign()})
            self.assertEqual(good.status_code, 200)
            # And a client cannot choose its own URL by sending its own headers.
            spoofed = gateway.client.post(
                "/v1/provider/voice", content=urlencode({**self.PARAMS, "CallSid": "CA2"}),
                headers={**kit.FORM, "Host": "evil.example", "X-Twilio-Signature": self.sign({**self.PARAMS, "CallSid": "CA2"}, url="https://evil.example/v1/provider/voice")},
            )
            self.assertEqual(spoofed.status_code, 403)

    def test_a_query_string_is_part_of_what_was_signed(self):
        with Harness() as gateway:
            params = self.PARAMS
            url = kit.BASE + "/v1/provider/voice?campaign=a"
            response = gateway.client.post("/v1/provider/voice?campaign=a", content=urlencode(params), headers={**kit.FORM, "X-Twilio-Signature": signature.compute(kit.PROVIDER_TOKEN, url, list(params.items()))})
            self.assertEqual(response.status_code, 200)

    def test_a_body_that_is_not_valid_form_data_is_a_validation_error_not_a_crash(self):
        with Harness() as gateway:
            response = gateway.client.post("/v1/provider/voice", content=b"\xff\xfe\x00", headers={**kit.FORM, "X-Twilio-Signature": "x"})
        self.assertEqual((response.status_code, error(response)["code"]), (422, "validation_failed"))

    def test_a_signed_request_missing_required_fields_names_what_is_missing(self):
        with Harness() as gateway:
            response = gateway.incoming.__self__.signed_post("/v1/provider/voice", {"CallSid": "CA1"})
        failure = error(response)
        self.assertEqual((response.status_code, failure["code"]), (422, "validation_failed"))
        self.assertIn("From", failure["message"])


# MARK: Incoming calls and status

class IncomingCallTests(unittest.TestCase):
    def test_a_call_to_a_customers_number_starts_a_conversation(self):
        with Harness() as gateway:
            response = gateway.incoming()
            relay = xml(response).find("./Connect/ConversationRelay")
            call = gateway.call("CA0001")
        self.assertEqual((response.status_code, response.headers["content-type"]), (200, "application/xml"))
        self.assertEqual(relay.get("url"), kit.WSS)
        self.assertEqual(relay.find("Parameter").get("value"), call.id)
        self.assertEqual((call.state, call.customer_id, call.caller_number, call.transfer), ("received", "customer-a", CALLER_NUMBER, "none"))
        self.assertIn("AI secretary", relay.get("welcomeGreeting"))

    def test_the_greeting_uses_the_owners_name_only_once_the_customer_authorized_it(self):
        with Harness() as gateway:
            plain = xml(gateway.incoming("CA1")).find(".//ConversationRelay").get("welcomeGreeting")
            gateway.client.put("/v1/telephone/profile", json=profile_body(), headers=gateway.headers(**{"Idempotency-Key": "key-0123456789abcdef"}))
            named = xml(gateway.incoming("CA2")).find(".//ConversationRelay").get("welcomeGreeting")
        self.assertNotIn("Alex", plain)
        self.assertEqual(named, "Hello, I'm Alex's AI secretary. May I have your name and the reason for your call?")

    def test_the_same_incoming_call_delivered_twice_gets_the_same_instructions_and_one_record(self):
        with Harness() as gateway:
            first = gateway.incoming()
            again = gateway.incoming()
            records = gateway.store.calls_for_customer("customer-a")
        self.assertEqual(first.text, again.text)
        self.assertEqual(len(records), 1)

    def test_a_number_no_customer_owns_is_rejected_and_nothing_is_recorded(self):
        with Harness() as gateway:
            response = gateway.incoming("CA1", called="+15550999")
            self.assertEqual(xml(response).tag, "Response")
            self.assertIsNotNone(xml(response).find("Reject"))
            self.assertIsNone(gateway.call("CA1"))

    def test_a_paused_suspended_or_exhausted_customer_takes_the_fallback_route(self):
        cases = {
            "paused": dict(screening="paused"),
            "suspended": dict(suspended=True),
            "exhausted": dict(minutes_limit=5),
        }
        for name, change in cases.items():
            with self.subTest(name), Harness() as gateway:
                gateway.store.ensure_customer("customer-a", **change)
                if name == "exhausted":
                    gateway.store.add_usage_minutes("customer-a", 5)
                response = gateway.incoming()
                self.assertIsNotNone(xml(response).find("Say"), "no relay is started")
                self.assertEqual(gateway.call("CA0001").state, "fallback")

    def test_a_configured_fallback_destination_is_dialed(self):
        with Harness(fallback_destination="+15550123") as gateway:
            gateway.store.ensure_customer("customer-a", screening="paused")
            self.assertEqual(xml(gateway.incoming()).find("Dial").text, "+15550123")


class CallStatusTests(unittest.TestCase):
    def test_status_callbacks_drive_the_state_machine_and_the_provider_reports_the_duration(self):
        with Harness() as gateway:
            gateway.incoming()
            self.assertEqual(gateway.status("CA0001", "ringing").status_code, 204)
            self.assertEqual(gateway.call("CA0001").state, "received", "ringing changes nothing the gateway tracks")
            gateway.status("CA0001", "in-progress")
            self.assertEqual(gateway.call("CA0001").state, "connected")
            gateway.status("CA0001", "completed", CallDuration="73")
            call = gateway.call("CA0001")
        self.assertEqual((call.state, call.duration_seconds), ("completed", 73))

    def test_repeated_and_late_callbacks_change_nothing_more(self):
        with Harness() as gateway:
            gateway.incoming()
            for _ in range(3):
                gateway.status("CA0001", "in-progress", SequenceNumber="1")
            gateway.status("CA0001", "completed", CallDuration="10", SequenceNumber="2")
            gateway.status("CA0001", "in-progress", SequenceNumber="3")  # arrives late
            gateway.status("CA0001", "completed", CallDuration="99", SequenceNumber="2")  # delivered again
            call = gateway.call("CA0001")
            dispositions = [(e["name"], e["disposition"]) for e in gateway.store.events(call.id)]
        self.assertEqual((call.state, call.duration_seconds), ("completed", 10))
        self.assertEqual(dispositions.count(("provider.callAnswered", "applied")), 1)
        self.assertIn(("provider.callAnswered", "duplicate"), dispositions)
        self.assertIn(("provider.callAnswered", "terminal"), dispositions)

    def test_a_call_that_ends_before_it_was_answered_is_missed(self):
        with Harness() as gateway:
            gateway.incoming()
            gateway.status("CA0001", "no-answer")
            self.assertEqual(gateway.call("CA0001").state, "missed")

    def test_a_status_for_a_call_the_gateway_never_saw_is_acknowledged_and_ignored(self):
        with Harness() as gateway:
            self.assertEqual(gateway.status("CAunknown", "completed").status_code, 204)


# MARK: The conversation

class ConversationTests(unittest.TestCase):
    def test_the_connection_must_carry_the_providers_signature(self):
        with Harness() as gateway:
            gateway.answered_call()
            for header in (None, "forged", signature.compute("another-token", kit.WSS, [])):
                with self.subTest(header=header), self.assertRaises(WebSocketDisconnect) as caught:
                    with gateway.conversation(signature_header=header):
                        pass
                self.assertEqual(caught.exception.code, 1008)

    def test_a_setup_for_an_unknown_call_or_the_wrong_call_sid_is_refused(self):
        with Harness() as gateway:
            call = gateway.answered_call()
            header = {"X-Twilio-Signature": signature.compute(kit.PROVIDER_TOKEN, kit.WSS, [])}
            with gateway.client.websocket_connect("/v1/relay", headers=header) as socket:
                socket.send_text(json.dumps({"type": "setup", "sessionId": "S", "callSid": "CA0001", "customParameters": {"callReference": "no-such-call"}}))
                with self.assertRaises(WebSocketDisconnect):
                    socket.receive_json()
            with gateway.client.websocket_connect("/v1/relay", headers=header) as socket:
                socket.send_text(json.dumps({"type": "setup", "sessionId": "S", "callSid": "CAsomeone-else", "customParameters": {"callReference": call.id}}))
                with self.assertRaises(WebSocketDisconnect):
                    socket.receive_json()
            self.assertEqual(gateway.call("CA0001").state, "connected", "neither refused connection started the conversation")

    def test_nothing_is_accepted_before_the_setup_message(self):
        with Harness() as gateway:
            gateway.answered_call()
            header = {"X-Twilio-Signature": signature.compute(kit.PROVIDER_TOKEN, kit.WSS, [])}
            with gateway.client.websocket_connect("/v1/relay", headers=header) as socket:
                socket.send_text(json.dumps({"type": "prompt", "voicePrompt": "hello", "last": True}))
                with self.assertRaises(WebSocketDisconnect):
                    socket.receive_json()

    def test_taking_a_message_from_greeting_to_goodbye(self):
        with Harness() as gateway:
            call = gateway.answered_call()
            with gateway.conversation() as talk:
                talk.setup()
                self.assertTrue(talk.say("Hi, my name is Sam Lee and I'm calling about the invoice").startswith("Thanks Sam Lee."))
                self.assertIn("5 5 5 0 1 4 2 7 7 7", talk.say("my number is 555 014 2777"))
                self.assertIn("Goodbye", talk.say("yes"))
                talk.expect_end()
            self.assertEqual(gateway.call("CA0001").state, "ending")
            gateway.relay_action("CA0001", SessionId="SESSION1", SessionStatus="completed")
            gateway.status("CA0001", "completed", CallDuration="64")
            record = gateway.client.get(f"/v1/calls/{call.id}", headers=gateway.headers()).json()
        self.assertEqual((record["state"], record["durationSeconds"], record["callerName"]), ("completed", 64, "Sam Lee"))
        self.assertEqual({f["kind"] for f in record["followUps"]}, {"message", "callback"})
        self.assertTrue(all(f["status"] == "open" for f in record["followUps"]))
        self.assertIn("Sam Lee", record["summary"])
        self.assertEqual(record["actionsCompleted"], ["messageTaken", "callbackNoted"])
        self.assertEqual(record["permissionDecisions"][0]["decision"], "allowed")
        self.assertTrue(record["permissionDecisions"][0]["decidedAt"])

    def test_the_conversation_is_not_kept_after_the_call_ends(self):
        with Harness() as gateway:
            call = gateway.answered_call()
            with gateway.conversation() as talk:
                talk.setup()
                talk.say("This is Sam, please let him know I called")
                self.assertIsNotNone(gateway.store.call(call.id).conversation)
            gateway.status("CA0001", "completed", CallDuration="5")
            self.assertIsNone(gateway.store.call(call.id).conversation)

    def test_setup_starts_the_conversation_and_a_repeated_setup_is_absorbed(self):
        with Harness() as gateway:
            gateway.answered_call()
            with gateway.conversation() as talk:
                talk.setup()
                talk.say("This is Sam, tell him I called")
            with gateway.conversation() as talk:
                talk.setup()  # the same session id again
                # A reply proves the setup was handled; leaving at once could close the connection first.
                talk.say("This is Sam, tell him I called")
                self.assertEqual(gateway.call("CA0001").state, "conversing")
            names = [(e["name"], e["disposition"]) for e in gateway.store.events(gateway.call("CA0001").id) if e["name"] == "provider.relaySetup"]
        self.assertEqual(names, [("provider.relaySetup", "applied"), ("provider.relaySetup", "duplicate")])

    def test_an_interruption_stops_the_reply_and_the_history_keeps_only_what_was_heard(self):
        with Harness(token_delay=0.4) as gateway:
            call = gateway.answered_call()
            with gateway.conversation() as talk:
                talk.setup()
                talk.ws.send_text(json.dumps({"type": "prompt", "voicePrompt": "I'm Sam and I'd like a meeting on Tuesday", "last": True}))
                first = talk.ws.receive_json()
                self.assertEqual(first["type"], "text")
                self.assertFalse(first["last"])
                talk.interrupt("I can't confirm")
                # The next thing the caller says gets its own answer; nothing left over from the interrupted one arrives first.
                answer = talk.say("555 014 2777")
                self.assertTrue(answer.startswith("To confirm: a message from Sam"), answer)
            history = gateway.store.call(call.id).conversation["history"]
        self.assertIn({"role": "secretary", "text": "I can't confirm", "interrupted": True}, history)

    def test_the_provider_may_split_an_utterance_and_only_the_last_part_starts_a_reply(self):
        with Harness() as gateway:
            gateway.answered_call()
            with gateway.conversation() as talk:
                talk.setup()
                talk.ws.send_text(json.dumps({"type": "prompt", "voicePrompt": "This is Sam", "last": False}))
                talk.ws.send_text(json.dumps({"type": "prompt", "voicePrompt": "tell him I called", "last": True}))
                self.assertIn("Thanks Sam", talk.hear())

    def test_a_dropped_connection_is_resumed_by_a_new_one_with_the_conversation_intact(self):
        with Harness() as gateway:
            gateway.answered_call()
            with gateway.conversation() as talk:
                talk.setup(session="S-first")
                talk.say("I'm Pat and I'd like to leave a message about the delivery")
            # The provider reconnects (applicationReconnect) and replays; the call carries on.
            with gateway.conversation() as talk:
                talk.setup(session="S-second", connection="reconnect", attempt=1)
                self.assertIn("a message from Pat about", talk.say("555 014 2777"))
                self.assertIn("Goodbye", talk.say("yes"))
                # The state changes when the gateway ends the session, which is after the goodbye is spoken.
                talk.expect_end()
            self.assertEqual(gateway.call("CA0001").state, "ending")

    def test_unexpected_messages_are_survived_and_provider_errors_are_recorded(self):
        with Harness() as gateway:
            gateway.answered_call()
            with gateway.conversation() as talk:
                talk.setup()
                talk.ws.send_text("this is not json")
                talk.ws.send_text(json.dumps(["not", "an", "object"]))
                talk.ws.send_text(json.dumps({"type": "somethingNew"}))
                talk.ws.send_text(json.dumps({"type": "dtmf", "digit": "1"}))
                talk.ws.send_text(json.dumps({"type": "error", "description": "invalid message sent by the application"}))
                self.assertIn("Thanks Sam", talk.say("This is Sam, tell him I called"), "the conversation still works")
            noted = [e for e in gateway.store.events(gateway.call("CA0001").id) if e["name"] == "relay.error"]
        self.assertEqual(len(noted), 1)
        self.assertIn("invalid message sent by the application", noted[0]["detail"])

    def test_a_failing_intelligence_is_recorded_with_its_real_error_and_the_script_takes_over(self):
        class Broken:
            calls = 0

            async def reply(self, *args, **kwargs):
                Broken.calls += 1
                raise RuntimeError("model endpoint returned 503")

        with Harness(intelligence=Broken()) as gateway:
            gateway.answered_call()
            with gateway.conversation() as talk:
                talk.setup()
                self.assertIn("Thanks Sam", talk.say("This is Sam, tell him I called"))
                self.assertIn("5 5 5 0 1 4 2 7 7 7", talk.say("555 014 2777"))
            details = [e["detail"] for e in gateway.store.events(gateway.call("CA0001").id) if e["name"] == "intelligence.failed"]
        self.assertEqual(Broken.calls, 1, "once it has failed it is not asked again during this call")
        self.assertEqual(len(details), 1)
        self.assertIn("RuntimeError: model endpoint returned 503", details[0])

    def test_the_conversation_limit_ends_the_call_politely(self):
        with Harness(sweep_interval=0.05, max_conversation_seconds=60) as gateway:
            gateway.answered_call()
            with gateway.conversation() as talk:
                talk.setup()
                talk.say("This is Sam, tell him I called")
                gateway.clock.advance(61)
                self.assertIn("I have to end the call now", talk.hear())
                talk.expect_end()
            self.assertEqual(gateway.call("CA0001").state, "ending")

    def test_a_provider_failure_ends_in_the_fallback_route(self):
        with Harness() as gateway:
            gateway.answered_call()
            with gateway.conversation() as talk:
                talk.setup()
            response = gateway.relay_action("CA0001", SessionId="SESSION1", SessionStatus="failed", ErrorCode="64101")
            call = gateway.call("CA0001")
        self.assertIsNotNone(xml(response).find("Say"))
        self.assertEqual(call.state, "fallback")

    def test_a_relay_that_never_starts_sends_the_call_to_the_fallback_after_the_watchdog(self):
        with Harness(sweep_interval=0.05) as gateway:
            gateway.answered_call()
            gateway.clock.advance(gateway.service.spec["defaults"]["relaySetupSeconds"] + 1)
            deadline = time.time() + 5
            while gateway.call("CA0001").state != "fallback" and time.time() < deadline:
                time.sleep(0.02)
            self.assertEqual(gateway.call("CA0001").state, "fallback")

    def test_what_a_caller_says_never_reaches_the_logs(self):
        stream = io.StringIO()
        logger = logging_setup.configure(stream=stream)
        try:
            with Harness() as gateway:
                gateway.answered_call()
                with gateway.conversation() as talk:
                    talk.setup()
                    talk.say("My name is Zebedee Quux and my number is 555 014 2777, about the secret invoice")
                    talk.say("555 014 2777")
        finally:
            logging_setup.reset()
        output = stream.getvalue()
        self.assertTrue(output, "the gateway does log")
        for private in ("Zebedee", "Quux", "secret invoice", "555 014 2777", "5550142777", CALLER_NUMBER, OWNER_NUMBER):
            self.assertNotIn(private, output)
        for line in output.splitlines():
            json.loads(line)


# MARK: Transfer

class TransferTests(unittest.TestCase):
    URGENT = "I'm Sam and I need to speak to Alex, it's urgent"

    def start(self, gateway):
        gateway.answered_call()
        return gateway.conversation()

    def test_a_transfer_is_requested_confirmed_and_bridged_only_by_the_provider(self):
        with Harness(transfer_enabled=True) as gateway:
            with self.start(gateway) as talk:
                talk.setup()
                self.assertIn("I'll see whether they can take your call", talk.say(self.URGENT))
                handoff = talk.expect_end()
            hand = json.loads(handoff["handoffData"])
            call = gateway.call("CA0001")
            self.assertEqual((hand["reasonCode"], hand["callReference"], call.state, call.transfer), ("owner-transfer", call.id, "transferPending", "requested"))
            self.assertEqual(call.transfer_attempts, 1)

            dial = xml(gateway.relay_action("CA0001", SessionId="SESSION1", HandoffData=handoff["handoffData"]))
            self.assertEqual(dial.find("Dial/Client").text, "customer-customer-a")
            self.assertTrue(gateway.call("CA0001").handoff_confirmed)

            gateway.transfer_status("CA0001", CallStatus="ringing")
            self.assertEqual((gateway.call("CA0001").state, gateway.call("CA0001").transfer), ("transferRinging", "ringing"))
            gateway.transfer_status("CA0001", CallStatus="answered")
            self.assertEqual((gateway.call("CA0001").state, gateway.call("CA0001").transfer), ("bridged", "bridged"))
            gateway.status("CA0001", "completed", CallDuration="200")
            final = gateway.call("CA0001")
        self.assertEqual((final.state, final.transfer), ("completed", "completed"))

    def test_a_failed_transfer_returns_the_caller_to_the_secretary_and_is_never_shown_as_completed(self):
        with Harness(transfer_enabled=True) as gateway:
            with self.start(gateway) as talk:
                talk.setup()
                talk.say(self.URGENT)
                handoff = talk.expect_end()
            gateway.relay_action("CA0001", SessionId="SESSION1", HandoffData=handoff["handoffData"])
            back = xml(gateway.transfer_status("CA0001", DialCallStatus="no-answer"))
            relay = back.find("./Connect/ConversationRelay")
            self.assertEqual(relay.find("Parameter[@name='resume']").get("value"), "transferFailed")
            self.assertIn("couldn't reach them", relay.get("welcomeGreeting"))
            call = gateway.call("CA0001")
            self.assertEqual((call.state, call.transfer), ("transferFailed", "failed"))

            with gateway.conversation() as talk:
                talk.setup(session="SESSION2", extra={"resume": "transferFailed"})
                self.assertIn("Thanks Sam", talk.say("It's Sam, please tell him I called"))
            self.assertEqual(gateway.call("CA0001").state, "conversing")

    def test_the_transfer_limit_is_enforced_by_the_state_machine_and_the_caller_is_told(self):
        with Harness(transfer_enabled=True, max_transfer_attempts=1) as gateway:
            with self.start(gateway) as talk:
                talk.setup()
                talk.say(self.URGENT)
                handoff = talk.expect_end()
            gateway.relay_action("CA0001", SessionId="SESSION1", HandoffData=handoff["handoffData"])
            gateway.transfer_status("CA0001", DialCallStatus="busy")
            with gateway.conversation() as talk:
                talk.setup(session="SESSION2", extra={"resume": "transferFailed"})
                spoken = talk.say("Please put me through, it's urgent")
            self.assertIn("aren't able to take calls right now", spoken)
            self.assertEqual(gateway.call("CA0001").transfer_attempts, 1)

    def test_transfers_are_off_unless_enabled(self):
        with Harness() as gateway:
            with self.start(gateway) as talk:
                talk.setup()
                self.assertIn("aren't able to take calls", talk.say(self.URGENT))
            self.assertEqual(gateway.call("CA0001").state, "conversing")
            decisions = gateway.call("CA0001").permission_decisions
        self.assertEqual((decisions[0]["action"], decisions[0]["decision"]), ("transferCall", "denied"))

    def test_the_same_callback_delivered_twice_gets_the_same_answer_and_applies_once(self):
        with Harness(transfer_enabled=True) as gateway:
            with self.start(gateway) as talk:
                talk.setup()
                talk.say(self.URGENT)
                handoff = talk.expect_end()
            first = gateway.relay_action("CA0001", SessionId="SESSION1", HandoffData=handoff["handoffData"])
            again = gateway.relay_action("CA0001", SessionId="SESSION1", HandoffData=handoff["handoffData"])
            applied = [e for e in gateway.store.events(gateway.call("CA0001").id) if e["name"] == "provider.relayEnded"]
        self.assertEqual(first.text, again.text)
        self.assertEqual(len(applied), 1)


# MARK: Restart

class RestartTests(unittest.TestCase):
    def test_a_restart_keeps_the_call_its_conversation_and_its_history(self):
        directory, path = kit.temporary_database()
        with directory:
            clock = kit.FakeClock()
            with Harness(database=path, clock=clock) as before:
                before.answered_call()
                with before.conversation() as talk:
                    talk.setup()
                    talk.say("I'm Sam and I'd like to leave a message about the delivery")
                call_id = before.call("CA0001").id
            with Harness(database=path, clock=clock) as after:
                call = after.call("CA0001")
                self.assertEqual((call.id, call.state), (call_id, "conversing"))
                with after.conversation() as talk:
                    talk.setup(session="S-after", connection="reconnect", attempt=1)
                    self.assertIn("a message from Sam about", talk.say("555 014 2777"))
                events = [e["name"] for e in after.store.events(call_id)]
        self.assertEqual(events.count("provider.callAnswered"), 1)

    def test_events_replayed_after_a_restart_are_still_recognised_as_duplicates(self):
        directory, path = kit.temporary_database()
        with directory:
            with Harness(database=path) as before:
                before.incoming()
                before.status("CA0001", "in-progress", SequenceNumber="1")
            with Harness(database=path) as after:
                after.status("CA0001", "in-progress", SequenceNumber="1")
                dispositions = [e["disposition"] for e in after.store.events(after.call("CA0001").id) if e["name"] == "provider.callAnswered"]
        self.assertEqual(dispositions, ["applied", "duplicate"])

    def test_startup_fires_deadlines_that_passed_while_the_gateway_was_down(self):
        directory, path = kit.temporary_database()
        with directory:
            clock = kit.FakeClock()
            with Harness(database=path, clock=clock) as before:
                before.answered_call()
            clock.advance(3600)
            with Harness(database=path, clock=clock) as after:
                self.assertEqual(after.call("CA0001").state, "fallback")
                recovery = after.app.state.recovery
                self.assertEqual([a.event.name for a in recovery.applied], ["timeout.relaySetup"])
                self.assertIn("1 deadlines fired", after.client.get("/v1/ready").json()["checks"]["recovery"])


# MARK: Customer endpoints

class CustomerEndpointTests(unittest.TestCase):
    KEY = {"Idempotency-Key": "0123456789abcdef-key"}

    def test_a_token_is_required_and_every_failure_says_why(self):
        with Harness() as gateway:
            cases = {
                "none": {},
                "wrong scheme": {"Authorization": "Basic abc"},
                "garbage": {"Authorization": "Bearer nonsense"},
                "expired": {"Authorization": f"Bearer {gateway.token(lifetime=10)}"},
            }
            responses = {}
            gateway.clock.advance(0)
            for name, headers in cases.items():
                responses[name] = gateway.client.get("/v1/calls", headers={**headers, "X-AiNanBan-App-Version": "0.5.0"})
                if name == "expired":
                    pass
            gateway.clock.advance(100)
            responses["expired"] = gateway.client.get("/v1/calls", headers={**cases["expired"], "X-AiNanBan-App-Version": "0.5.0"})
        for name, response in responses.items():
            with self.subTest(name):
                failure = error(response)
                self.assertEqual((response.status_code, failure["code"], failure["stage"], failure["retryable"]), (401, "unauthenticated", "authentication", False))
        self.assertIn("expired", error(responses["expired"])["message"])

    def test_the_app_version_must_be_present_and_recent_enough(self):
        with Harness() as gateway:
            missing = gateway.client.get("/v1/calls", headers={"Authorization": gateway.headers()["Authorization"]})
            old = gateway.client.get("/v1/calls", headers=gateway.headers(version="0.4.0"))
            current = gateway.client.get("/v1/calls", headers=gateway.headers(version="0.5.0"))
        self.assertEqual((missing.status_code, error(missing)["code"]), (422, "validation_failed"))
        self.assertEqual((old.status_code, error(old)["code"]), (426, "app_version_unsupported"))
        self.assertEqual(current.status_code, 200)

    def test_requests_are_rate_limited_with_a_retry_hint(self):
        with Harness(rate_limit_per_minute=3) as gateway:
            statuses = [gateway.client.get("/v1/calls", headers=gateway.headers()).status_code for _ in range(3)]
            limited = gateway.client.get("/v1/calls", headers=gateway.headers())
        self.assertEqual(statuses, [200, 200, 200])
        self.assertEqual((limited.status_code, error(limited)["code"], error(limited)["retryable"]), (429, "rate_limited", True))
        self.assertGreaterEqual(int(limited.headers["Retry-After"]), 1)

    def test_without_a_verifier_no_customer_can_authenticate(self):
        with Harness(customer_token_secret=None) as gateway:
            response = gateway.client.get("/v1/calls", headers={"Authorization": "Bearer x", "X-AiNanBan-App-Version": "0.5.0"})
            ready = gateway.client.get("/v1/ready").json()["checks"]["customerVerifier"]
        self.assertEqual((response.status_code, error(response)["code"]), (401, "unauthenticated"))
        self.assertIn("no customer token verifier", error(response)["message"])
        self.assertEqual(ready, "unavailable")

    # Profile

    def put(self, gateway, body, *, customer="customer-a", key=None):
        return gateway.client.put("/v1/telephone/profile", json=body, headers=gateway.headers(customer, **(key or self.KEY)))

    def test_the_profile_lifecycle(self):
        with Harness() as gateway:
            headers = gateway.headers()
            self.assertEqual(error(gateway.client.get("/v1/telephone/profile", headers=headers))["code"], "not_found")
            stored = self.put(gateway, profile_body())
            self.assertEqual(stored.status_code, 200)
            self.assertEqual(stored.json()["updatedAt"], datetime.fromtimestamp(gateway.clock(), tz=timezone.utc).isoformat().replace("+00:00", "Z"), "the server sets the time")
            self.assertEqual(gateway.client.get("/v1/telephone/profile", headers=headers).json()["version"], 1)
            self.assertEqual(gateway.client.delete("/v1/telephone/profile", headers=headers).status_code, 204)
            self.assertEqual(gateway.client.get("/v1/telephone/profile", headers=headers).status_code, 404)

    def test_a_profile_write_needs_an_idempotency_key_and_repeats_return_the_first_answer(self):
        with Harness() as gateway:
            body = profile_body()
            without = gateway.client.put("/v1/telephone/profile", json=body, headers=gateway.headers())
            self.assertEqual((without.status_code, error(without)["code"]), (422, "validation_failed"))
            first = self.put(gateway, body)
            gateway.clock.advance(600)
            repeat = self.put(gateway, body)
            different = self.put(gateway, profile_body(version=2, items=[]))
        self.assertEqual(first.json(), repeat.json(), "the repeat is answered from the first response, unchanged")
        self.assertEqual((different.status_code, error(different)["code"]), (409, "idempotency_conflict"))

    def test_a_stale_device_cannot_overwrite_a_newer_profile(self):
        with Harness() as gateway:
            self.assertEqual(self.put(gateway, profile_body(version=3, items=[]), key={"Idempotency-Key": "newer-key-0123456789"}).status_code, 200)
            stale = self.put(gateway, profile_body(version=2), key={"Idempotency-Key": "stale-key-0123456789"})
        self.assertEqual((stale.status_code, error(stale)["code"]), (409, "version_conflict"))
        self.assertIn("version 3", error(stale)["message"])

    def test_invalid_profiles_are_refused_without_echoing_what_was_sent(self):
        with Harness() as gateway:
            card = self.put(gateway, profile_body(items=[item("professionalInformation", "Card 4111 1111 1111 1111", id_="00000000-0000-4000-8000-000000000009")]), key={"Idempotency-Key": "card-key-0123456789ab"})
            extra = self.put(gateway, {**profile_body(), "memory": ["private"]}, key={"Idempotency-Key": "extra-key-0123456789a"})
        for response in (card, extra):
            self.assertEqual((response.status_code, error(response)["code"]), (422, "validation_failed"))
        self.assertNotIn("4111", card.text)
        self.assertNotIn("private", extra.text)

    def test_one_customer_cannot_write_or_read_anothers_profile(self):
        with Harness() as gateway:
            forged = self.put(gateway, profile_body("customer-b"))
            self.assertEqual((forged.status_code, error(forged)["code"]), (403, "forbidden"))
            self.put(gateway, profile_body("customer-a"))
            other = gateway.client.get("/v1/telephone/profile", headers=gateway.headers("customer-b"))
        self.assertEqual(other.status_code, 404)

    def test_revoking_or_removing_a_profile_takes_effect_on_the_next_call(self):
        with Harness() as gateway:
            self.put(gateway, profile_body())
            known = xml(gateway.incoming("CA1")).find(".//ConversationRelay").get("welcomeGreeting")
            self.put(gateway, profile_body(version=2, revoked=True), key={"Idempotency-Key": "revoke-key-0123456789"})
            revoked = xml(gateway.incoming("CA2")).find(".//ConversationRelay").get("welcomeGreeting")
        self.assertIn("Alex", known)
        self.assertNotIn("Alex", revoked)

    def test_a_revoked_item_is_not_used_during_a_call_already_in_progress(self):
        with Harness() as gateway:
            self.put(gateway, profile_body())
            gateway.answered_call()
            with gateway.conversation() as talk:
                talk.setup()
                self.assertIn("nine to five", talk.say("Hi I'm Sam, what are your opening hours?"))
                items = [item("preferredName", "Alex", id_="00000000-0000-4000-8000-000000000001"), item("workingHours", "Monday to Friday, nine to five", id_="00000000-0000-4000-8000-000000000002", revoked=True)]
                self.put(gateway, profile_body(version=2, items=items), key={"Idempotency-Key": "revoke-item-0123456789"})
                self.assertIn("don't have that information", talk.say("And what are your opening hours again?"))

    # Calls

    def make_calls(self, gateway, count=3):
        for index in range(count):
            gateway.clock.advance(10)
            gateway.incoming(f"CA{index}")

    def test_calls_are_listed_newest_first_in_pages(self):
        with Harness() as gateway:
            self.make_calls(gateway)
            headers = gateway.headers()
            first = gateway.client.get("/v1/calls?limit=2", headers=headers).json()
            second = gateway.client.get(f"/v1/calls?limit=2&cursor={first['nextCursor']}", headers=headers).json()
        self.assertEqual([c["providerCallId"] for c in first["items"]], ["CA2", "CA1"])
        self.assertEqual([c["providerCallId"] for c in second["items"]], ["CA0"])
        self.assertIsNone(second["nextCursor"])

    def test_bad_paging_parameters_are_validation_errors(self):
        with Harness() as gateway:
            for query in ("limit=0", "limit=101", "cursor=not-a-cursor"):
                with self.subTest(query):
                    response = gateway.client.get(f"/v1/calls?{query}", headers=gateway.headers())
                    self.assertEqual((response.status_code, error(response)["code"]), (422, "validation_failed"))

    def test_a_customer_sees_only_their_own_calls_and_anothers_look_like_they_do_not_exist(self):
        with Harness() as gateway:
            gateway.incoming("CA1")
            call_id = gateway.call("CA1").id
            gateway.store.ensure_customer("customer-b")
            listed = gateway.client.get("/v1/calls", headers=gateway.headers("customer-b")).json()
            read = gateway.client.get(f"/v1/calls/{call_id}", headers=gateway.headers("customer-b"))
            deleted = gateway.client.delete(f"/v1/calls/{call_id}", headers=gateway.headers("customer-b"))
            missing = gateway.client.get("/v1/calls/00000000-0000-4000-8000-000000000000", headers=gateway.headers("customer-b"))
            still_there = gateway.call("CA1")
        self.assertEqual(listed["items"], [])
        self.assertEqual((read.status_code, deleted.status_code), (404, 404))
        self.assertEqual(error(read)["message"], error(missing)["message"])
        self.assertIsNotNone(still_there)

    def test_deleting_a_call_removes_it_and_its_history(self):
        with Harness() as gateway:
            gateway.incoming("CA1")
            call_id = gateway.call("CA1").id
            self.assertEqual(gateway.client.delete(f"/v1/calls/{call_id}", headers=gateway.headers()).status_code, 204)
            self.assertEqual(gateway.client.get(f"/v1/calls/{call_id}", headers=gateway.headers()).status_code, 404)
            self.assertEqual(gateway.store.events(call_id), [])

    def test_a_call_record_matches_the_contract_and_never_carries_reasoning_or_audio(self):
        with Harness() as gateway:
            gateway.incoming("CA1")
            record = gateway.client.get(f"/v1/calls/{gateway.call('CA1').id}", headers=gateway.headers()).json()
        schema = API["components"]["schemas"]["CallRecord"]
        self.assertTrue(set(schema["required"]) <= set(record))
        self.assertTrue(set(record) <= set(schema["properties"]))
        self.assertIn(record["state"], API["components"]["schemas"]["CallState"]["enum"])
        self.assertIn(record["transfer"], API["components"]["schemas"]["TransferStatus"]["enum"])
        self.assertIn(record["category"], API["components"]["schemas"]["RequestCategory"]["enum"])
        self.assertFalse(set(record) & {"reasoning", "thoughts", "audio", "recording", "conversation"})


# MARK: The contract

class ContractAgreementTests(unittest.TestCase):
    #: Operations in the contract that later milestones build. Listing them here makes a change to either side fail a test.
    NOT_BUILT = {
        ("POST", "/v1/voip/access-token"), ("DELETE", "/v1/voip/registration"), ("GET", "/v1/telephone/status"),
        ("PUT", "/v1/telephone/screening"), ("POST", "/v1/telephone/test-sessions"), ("GET", "/v1/usage"), ("DELETE", "/v1/account"),
    }

    def test_every_route_is_in_the_contract_and_every_contract_operation_is_built_or_listed_as_later(self):
        from fastapi.routing import APIRoute

        with Harness() as gateway:
            built = {
                (method, route.path.replace("{call_id}", "{callId}"))
                for route in gateway.app.routes if isinstance(route, APIRoute) for method in route.methods
            }
        documented = {(method.upper(), path) for path, item in API["paths"].items() for method in item if method in ("get", "put", "post", "delete")}
        self.assertEqual(built - documented, set(), "a route is built that the contract does not describe")
        self.assertEqual(documented - built, self.NOT_BUILT, "the contract and the built routes disagree about what is not built yet")

    def test_the_gateway_reports_the_contract_version_it_implements(self):
        from ainanban_gateway import API_VERSION

        self.assertEqual(API_VERSION, API["info"]["version"])

    def test_error_codes_the_contract_names_exist_in_the_gateway(self):
        from ainanban_gateway.errors import CODES

        described = API["components"]["schemas"]["Error"]["properties"]["code"]["description"]
        for code in ("unauthenticated", "forbidden", "not_found", "idempotency_conflict", "app_version_unsupported", "rate_limited", "usage_limit_reached", "signature_invalid", "profile_revoked", "validation_failed", "provider_error", "internal_error"):
            self.assertIn(code, described)
            self.assertIn(code, CODES)


if __name__ == "__main__":
    unittest.main()
