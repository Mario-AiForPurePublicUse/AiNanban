"""The gateway behind a real ASGI server on a loopback socket, played by a real HTTP and WebSocket client.

Everything else tests the application in-process. This starts uvicorn on 127.0.0.1 (an ephemeral port,
never reachable from outside this machine), plays one whole call with a made-up signing secret, shuts
the server down, and checks that start-up recovery, the deadline sweeper and the shutdown work for real.
No telephone provider is contacted and no external network is used.
"""

from __future__ import annotations

import asyncio
import json
import socket
import threading
import time
import unittest
from urllib.parse import urlencode

import gateway_testkit as kit  # skips this module when the gateway's dependencies are not installed

try:
    import httpx
    import uvicorn
    import websockets
except ModuleNotFoundError as missing:  # pragma: no cover
    raise unittest.SkipTest(f"{missing.name} is not installed") from None

from ainanban_gateway import signature
from ainanban_gateway.app import create_app


class LiveServer:
    def __init__(self, **overrides):
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            self.port = probe.getsockname()[1]
        self.settings = kit.settings(**overrides)
        self.app = create_app(self.settings, sweep_interval=0.05)
        self.app.state.gateway.store.assign_number(kit.OWNER_NUMBER, "customer-a")
        self.server = uvicorn.Server(uvicorn.Config(self.app, host="127.0.0.1", port=self.port, log_config=None, access_log=False))
        self.thread = threading.Thread(target=self.server.run, daemon=True)

    def __enter__(self) -> "LiveServer":
        self.thread.start()
        deadline = time.time() + 15
        while not self.server.started and time.time() < deadline:
            time.sleep(0.02)
        assert self.server.started, "the server did not start"
        return self

    def __exit__(self, *exc) -> None:
        self.server.should_exit = True
        self.thread.join(timeout=15)

    @property
    def http(self) -> str:
        return f"http://127.0.0.1:{self.port}"

    def post(self, path: str, params: dict[str, str]) -> httpx.Response:
        pairs = list(params.items())
        # The provider signs the public URL, not the loopback one the test connects to.
        sig = signature.compute(kit.PROVIDER_TOKEN, kit.BASE + path, pairs)
        return httpx.post(self.http + path, content=urlencode(pairs), headers={**kit.FORM, "X-Twilio-Signature": sig}, timeout=10)


class LiveGatewayTests(unittest.TestCase):
    def test_health_and_readiness_over_a_real_socket(self):
        with LiveServer() as live:
            self.assertEqual(httpx.get(live.http + "/v1/health", timeout=5).json()["status"], "ok")
            self.assertTrue(httpx.get(live.http + "/v1/ready", timeout=5).json()["ready"])

    def test_one_whole_call_through_a_real_server(self):
        async def conversation(url: str, call_id: str) -> list[str]:
            header = {"X-Twilio-Signature": signature.compute(kit.PROVIDER_TOKEN, kit.WSS, [])}
            heard: list[str] = []
            async with websockets.connect(url, additional_headers=header, open_timeout=10) as socket_:
                await socket_.send(json.dumps({"type": "setup", "sessionId": "S1", "callSid": "CA-live", "customParameters": {"callReference": call_id}}))

                async def say(text: str) -> str:
                    await socket_.send(json.dumps({"type": "prompt", "voicePrompt": text, "last": True}))
                    parts = []
                    while True:
                        message = json.loads(await asyncio.wait_for(socket_.recv(), 10))
                        parts.append(message["token"])
                        if message["last"]:
                            return "".join(parts)

                heard.append(await say("My name is Sam Lee and I'm calling about the invoice"))
                heard.append(await say("555 014 2777"))
                heard.append(await say("yes"))
                heard.append(json.loads(await asyncio.wait_for(socket_.recv(), 10))["type"])
            return heard

        with LiveServer() as live:
            response = live.post("/v1/provider/voice", {"CallSid": "CA-live", "From": kit.CALLER_NUMBER, "To": kit.OWNER_NUMBER})
            self.assertEqual(response.status_code, 200)
            self.assertIn("ConversationRelay", response.text)
            self.assertEqual(live.post("/v1/provider/call-status", {"CallSid": "CA-live", "CallStatus": "in-progress"}).status_code, 204)
            call = live.app.state.gateway.store.call_by_provider_id("CA-live")
            heard = asyncio.run(conversation(f"ws://127.0.0.1:{live.port}/v1/relay", call.id))
            self.assertTrue(heard[0].startswith("Thanks Sam Lee"))
            self.assertIn("Goodbye", heard[2])
            self.assertEqual(heard[3], "end")
            self.assertEqual(live.post("/v1/provider/relay-action", {"CallSid": "CA-live", "SessionId": "S1", "SessionStatus": "completed"}).status_code, 200)
            self.assertEqual(live.post("/v1/provider/call-status", {"CallSid": "CA-live", "CallStatus": "completed", "CallDuration": "31"}).status_code, 204)
            final = live.app.state.gateway.store.call(call.id)
            followups = live.app.state.gateway.store.followups(call.id)
        self.assertEqual((final.state, final.duration_seconds), ("completed", 31))
        self.assertEqual({f.kind for f in followups}, {"message", "callback"})

    def test_a_forged_request_is_refused_by_the_real_server_too(self):
        with LiveServer() as live:
            response = httpx.post(live.http + "/v1/provider/voice", content=urlencode({"CallSid": "CA1", "From": "+1", "To": kit.OWNER_NUMBER}), headers={**kit.FORM, "X-Twilio-Signature": "forged"}, timeout=5)
            self.assertEqual(response.status_code, 403)
            self.assertEqual(response.json()["error"]["code"], "signature_invalid")
            self.assertIsNone(live.app.state.gateway.store.call_by_provider_id("CA1"))

    def test_the_sweeper_runs_in_real_time_and_the_server_shuts_down_cleanly(self):
        with LiveServer(relay_setup_timeout_seconds=1) as live:
            live.post("/v1/provider/voice", {"CallSid": "CA-slow", "From": kit.CALLER_NUMBER, "To": kit.OWNER_NUMBER})
            live.post("/v1/provider/call-status", {"CallSid": "CA-slow", "CallStatus": "in-progress"})
            store = live.app.state.gateway.store
            deadline = time.time() + 10
            while store.call_by_provider_id("CA-slow").state != "fallback" and time.time() < deadline:
                time.sleep(0.05)
            self.assertEqual(store.call_by_provider_id("CA-slow").state, "fallback", "the one-second relay watchdog fired by itself")
        self.assertFalse(live.thread.is_alive(), "the server stopped")


if __name__ == "__main__":
    unittest.main()
