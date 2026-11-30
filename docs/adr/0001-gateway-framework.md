# 0001. Telephone gateway in Python with FastAPI

**Status:** Accepted for the local gateway: the version 0.5.0 brief asked for an executable FastAPI gateway, and it was built in `telephony/gateway` and tested against a simulated provider. Deploying it, choosing hosting and connecting a real provider are still the owner's decisions.

## Context

The gateway answers provider webhooks, holds a WebSocket open for every live call, drives the call state machine, calls a hosted language model, enforces permissions and writes call records. It must run independently of the phone. The brief asks for FastAPI or Node.js to be evaluated.

## Decision

Python with FastAPI (Starlette, asyncio, pydantic).

## Reasons

- **One schema for contract and validation.** FastAPI generates OpenAPI from its pydantic models and validates requests against them, and the same models can validate the structured action arguments a model proposes. [docs/api/openapi.json](../api/openapi.json) is written first and the models are then held to it.
- **The core already exists in Python.** The reference call state machine, the simulated provider and their 33 tests are standard-library Python reading the shared specification, so they become the gateway's core without a rewrite.
- **Streaming and model work fit.** Starlette's WebSocket support and asyncio suit one long-lived connection per call with token streaming, and Python is where the model-evaluation harness the brief asks for will most likely live.
- **Fewer moving parts.** `scripts/release.py` is already Python, so the repository needs one scripting language beside Swift.

## Consequences

- The gateway has its own runtime, dependencies, deployment and dependency-update process; nothing of it ships in the app.
- Python's concurrency needs care: any blocking or CPU-heavy call must stay off the event loop.
- Nothing was benchmarked. The choice rests on fit, not measured performance. Load behaviour under concurrent calls is a milestone B measurement.

## Alternatives

**Node.js with TypeScript** is equally capable of WebSockets and has an official Twilio helper library, and TypeScript gives static types. It would mean rewriting the existing reference logic, a second type system for the contract, and a different language for the model harness. It becomes the better choice if the people who will operate the gateway know Node and not Python.

## Not verified

The gateway runs locally (186 tests, including a run over a real loopback socket) with FastAPI 0.165.0, Starlette 1.10.0, pydantic 2.14.4 and uvicorn 0.55.0 in its own virtual environment. No throughput or latency figure was measured for either option, and no production concurrency was tested. SQLite is used for the local gateway; a production database is not chosen.
