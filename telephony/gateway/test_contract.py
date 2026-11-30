"""Checks that docs/api/openapi.json is internally consistent and agrees with the call state machine.

Run from the repository root:  python3 -m unittest discover -s telephony/gateway -v
"""

from __future__ import annotations

import json
import unittest
from pathlib import Path

import call_machine

ROOT = Path(__file__).resolve().parents[2]
API = json.loads((ROOT / "docs/api/openapi.json").read_text(encoding="utf-8"))
SPEC = call_machine.load_spec()

METHODS = ("get", "put", "post", "delete", "patch")
PHASES = {"B", "C", "D", "E", "F"}
# Issuing a token has no side effect worth deduplicating, so it needs no idempotency key.
NO_IDEMPOTENCY_KEY = {"issueVoipAccessToken"}


def operations():
    for path, item in API["paths"].items():
        for method in METHODS:
            if method in item:
                yield path, method, item[method]


def refs(node):
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "$ref":
                yield value
            else:
                yield from refs(value)
    elif isinstance(node, list):
        for value in node:
            yield from refs(value)


def resolve(ref: str):
    assert ref.startswith("#/"), ref
    node = API
    for part in ref[2:].split("/"):
        node = node[part]
    return node


class ContractIsConsistent(unittest.TestCase):
    def test_declares_openapi_3_1_and_a_semantic_version(self):
        self.assertTrue(API["openapi"].startswith("3.1"))
        self.assertRegex(API["info"]["version"], r"^\d+\.\d+\.\d+$")

    def test_every_reference_resolves(self):
        for ref in refs(API):
            with self.subTest(ref=ref):
                self.assertIsNotNone(resolve(ref))

    def test_operation_ids_are_unique_and_every_operation_is_documented(self):
        ids = [operation["operationId"] for _, _, operation in operations()]
        self.assertEqual(len(ids), len(set(ids)))
        for path, method, operation in operations():
            with self.subTest(operation=f"{method} {path}"):
                self.assertTrue(operation.get("summary"))
                self.assertTrue(operation.get("tags"))
                self.assertIn(operation.get("x-phase"), PHASES, "every operation names the milestone that builds it")
                codes = set(operation["responses"])
                self.assertTrue(any(code.startswith("2") for code in codes), "no success response")
                self.assertIn("default", codes, "no error response")

    def test_every_error_response_uses_the_shared_envelope(self):
        for path, method, operation in operations():
            for code, response in operation["responses"].items():
                if code == "default" or code.startswith(("4", "5")):
                    with self.subTest(operation=f"{method} {path}", code=code):
                        self.assertEqual(response, {"$ref": "#/components/responses/Error"})

    def test_provider_endpoints_use_the_signature_and_customer_endpoints_use_the_token(self):
        for path, method, operation in operations():
            with self.subTest(operation=f"{method} {path}"):
                schemes = {name for requirement in operation.get("security", []) for name in requirement}
                if path.startswith("/v1/provider/"):
                    self.assertEqual(schemes, {"providerSignature"})
                elif path in ("/v1/health", "/v1/ready"):
                    self.assertEqual(schemes, set())
                else:
                    self.assertEqual(schemes, {"customerBearer"})
                    self.assertIn("#/components/parameters/AppVersion", [p["$ref"] for p in operation["parameters"]])

    def test_mutating_customer_requests_carry_an_idempotency_key(self):
        for path, method, operation in operations():
            if path.startswith("/v1/provider/") or method not in ("post", "put") or operation["operationId"] in NO_IDEMPOTENCY_KEY:
                continue
            with self.subTest(operation=f"{method} {path}"):
                self.assertIn("#/components/parameters/IdempotencyKey", [p["$ref"] for p in operation["parameters"]])

    def test_no_real_host_is_baked_in(self):
        for server in API["servers"]:
            self.assertTrue(server["url"].endswith(".invalid"), "the contract must not point at a real server before one exists")

    def test_the_call_record_never_carries_model_reasoning_or_raw_audio(self):
        names = set(API["components"]["schemas"]["CallRecord"]["properties"])
        self.assertFalse(names & {"reasoning", "thoughts", "audio", "recording", "transcriptAudio"})


class ContractAgreesWithTheStateMachine(unittest.TestCase):
    def test_call_states_match_the_specification(self):
        self.assertEqual(API["components"]["schemas"]["CallState"]["enum"], list(SPEC["states"]))

    def test_transfer_statuses_match_the_specification(self):
        self.assertEqual(API["components"]["schemas"]["TransferStatus"]["enum"], SPEC["context"]["transfer"]["values"])

    def test_the_default_limits_in_the_specification_are_positive(self):
        for name, value in SPEC["defaults"].items():
            if name != "note":
                self.assertGreater(value, 0, name)


if __name__ == "__main__":
    unittest.main()
