"""One live conversation with a caller, over the provider's real-time conversation connection.

`RelaySession` knows the message formats (docs/api/README.md, "Conversation WebSocket") and nothing
about the web framework: it is given a `send` function and is fed each message the provider sends.

What it keeps true:

- **Each reply has a generation number.** A new utterance or an interruption bumps it, and a reply
  that is still being sent stops at once, so tokens the caller no longer wants are never sent.
- **The caller's words are the truth about what was heard.** On an interruption the text the caller
  actually heard replaces the rest of that reply in the history.
- **Reconnection restores the call.** The conversation state is saved after every turn, so a new
  connection for the same call (the provider replays up to ten seconds of events) carries on.
- **A failing intelligence does not drop the call.** If the configured intelligence raises, the
  failure is recorded with its real error and the fixed script takes over for the rest of the call.
- **The secretary proposes, the state machine decides.** A transfer happens only if the machine
  accepts `secretary.transferRequested`; otherwise the caller is told.

Logs never contain what the caller said.
"""

from __future__ import annotations

import asyncio
import json
import logging
from datetime import datetime, timezone
from typing import Awaitable, Callable

from call_machine import APPLIED, Event

from .calls import CallService
from .logging_setup import log
from .profile import ProfileService, ProfileView
from .provider import TelephoneProvider
from .secretary import ConversationContext, ScriptedSecretary, TelephoneIntelligence, Turn

logger = logging.getLogger("ainanban.gateway")

Send = Callable[[dict], Awaitable[None]]


class RelayRejected(Exception):
    """The connection must be closed: it is not for a call this gateway knows."""


class RelaySession:
    def __init__(
        self, *, service: CallService, profiles: ProfileService, provider: TelephoneProvider, send: Send,
        intelligence: TelephoneIntelligence, transfer_enabled: bool = False, token_delay: float = 0.0,
        script: TelephoneIntelligence | None = None,
    ):
        self.service = service
        self.profiles = profiles
        self.provider = provider
        self._raw_send = send
        self.intelligence = intelligence
        self.script = script or ScriptedSecretary()
        self.transfer_enabled = transfer_enabled
        self.token_delay = token_delay

        self.call_id: str | None = None
        self.customer_id: str | None = None
        self.context: ConversationContext | None = None
        self._generation = 0
        self._reply: asyncio.Task | None = None
        self._write = asyncio.Lock()
        self._committing = False
        self._pending_speech = ""
        self._spoken_so_far = ""
        self._using_script = False
        self._ending = False

    async def _send_message(self, message: dict) -> None:
        async with self._write:
            await self._raw_send(message)

    # MARK: Messages from the provider

    async def handle(self, message: dict) -> None:
        kind = message.get("type")
        if kind == "setup":
            await self._setup(message)
        elif self.call_id is None:
            raise RelayRejected("a message arrived before the setup message")
        elif kind == "prompt":
            await self._prompt(message)
        elif kind == "interrupt":
            await self._interrupt(message)
        elif kind == "dtmf":
            # Keypad digits are not used by the secretary. Only the fact that one was pressed is recorded.
            log(logger, logging.INFO, "relay.dtmf", call_id=self.call_id)
        elif kind == "error":
            await self._note("relay.error", f"the provider reported a conversation error: {str(message.get('description', ''))[:300]}")
        else:
            log(logger, logging.WARNING, "relay.unknown_message", call_id=self.call_id, kind=str(kind)[:40])

    async def _setup(self, message: dict) -> None:
        parameters = message.get("customParameters") or {}
        call_id = parameters.get("callReference")
        call = await asyncio.to_thread(self.service.store.call, call_id) if call_id else None
        if call is None:
            raise RelayRejected("the setup names no call this gateway knows")
        if message.get("callSid") != call.provider_call_id:
            raise RelayRejected("the setup's call identifier does not match the call it names")
        self.call_id, self.customer_id = call.id, call.customer_id
        event_id = f"relay-setup:{message.get('sessionId', '')}:{message.get('connectionType', 'initial')}:{message.get('reconnectAttempt', 0)}"
        applied = await asyncio.to_thread(self.service.apply, call.id, Event("provider.relaySetup", event_id=event_id))
        if applied.result.disposition not in (APPLIED, "ignored", "duplicate"):
            # The call is over or contradicts this connection: say nothing more and let the provider close it.
            await self._send_message({"type": "end"})
            raise RelayRejected(f"the call is {applied.result.state}: {applied.result.detail}")
        saved = call.conversation
        self.context = ConversationContext.from_dict(saved) if saved else ConversationContext(call_id=call.id)
        if parameters.get("resume") == "transferFailed":
            self.context.resumed_after_failed_transfer = True
            self.context.stage = "need_name"
        await self._persist()
        log(logger, logging.INFO, "relay.setup", call_id=call.id, reconnect=message.get("connectionType") == "reconnect")

    async def _prompt(self, message: dict) -> None:
        text = str(message.get("voicePrompt", ""))
        # The provider may split an utterance; only the last part starts a reply.
        self._pending_speech = f"{self._pending_speech} {text}".strip()
        if message.get("last", True) is False or not self._pending_speech:
            return
        utterance, self._pending_speech = self._pending_speech, ""
        await self._supersede()
        generation = self._generation
        assert self.context is not None
        self.context.remember("caller", utterance)
        self._reply = asyncio.create_task(self._respond(utterance, generation))

    async def _interrupt(self, message: dict) -> None:
        # The caller started talking. Whatever has not been sent is dropped, and the history keeps
        # what they actually heard.
        was_speaking = self._reply is not None and not self._reply.done() and not self._committing
        await self._supersede()
        heard = str(message.get("utteranceUntilInterrupt", "")).strip()
        if self.context is not None:
            history = self.context.history
            if was_speaking and heard:
                history.append({"role": "secretary", "text": heard, "interrupted": True})
            elif history and history[-1]["role"] == "secretary":
                history[-1]["text"] = heard
                history[-1]["interrupted"] = True
        await self._persist()

    async def _supersede(self) -> None:
        """A newer utterance or an interruption makes the reply in progress obsolete."""
        self._generation += 1
        await self._cancel_reply()

    # MARK: Replying

    async def _respond(self, utterance: str, generation: int) -> None:
        assert self.context is not None and self.customer_id is not None and self.call_id is not None
        try:
            # Deciding and recording are one unit: once the caller has said something that changes the
            # call (a "yes" that confirms a message), its effects are saved even if they then interrupt.
            self._committing = True
            try:
                profile = await asyncio.to_thread(self.profiles.view, self.customer_id, datetime.now(timezone.utc))
                turn = await self._ask(utterance, profile, await self._transfers_left())
                await self._record(turn)
            finally:
                self._committing = False
            if generation != self._generation:
                return
            await self._speak(turn.tokens, generation)
            if generation != self._generation:
                return
            self.context.remember("secretary", turn.text)
            await self._persist()
            if turn.transfer:
                await self._transfer()
            elif turn.end_call:
                await self._conclude()
        except asyncio.CancelledError:
            raise
        except Exception as error:  # noqa: BLE001 - say what failed, and do not leave the caller in silence
            await self._note("relay.reply_failed", f"{type(error).__name__}: {str(error)[:200]}")
            await self._send_message({"type": "text", "token": ScriptedSecretary.PHRASES["goodbye_failure"], "last": True})
            await self._send_message({"type": "end"})
            self._ending = True

    async def _ask(self, utterance: str, profile: ProfileView, transfers_left: bool) -> Turn:
        assert self.context is not None
        available = self.transfer_enabled and transfers_left
        brain = self.script if self._using_script else self.intelligence
        try:
            return await brain.reply(self.context, profile, utterance, transfer_available=available)
        except Exception as error:  # noqa: BLE001 - any failure of the intelligence must not drop the call
            if brain is self.script:
                raise
            self._using_script = True
            await self._note("intelligence.failed", f"the telephone intelligence failed ({type(error).__name__}: {str(error)[:200]}); continuing with the fixed script")
            return await self.script.reply(self.context, profile, utterance, transfer_available=available)

    async def _record(self, turn: Turn) -> None:
        assert self.call_id is not None
        call = await asyncio.to_thread(
            self.service.record_outcome, self.call_id, category=turn.category, caller_name=turn.caller_name, summary=turn.summary,
            information_used=turn.information_used, actions_proposed=turn.actions_proposed, actions_completed=turn.actions_completed,
            decisions=[{**item, "decidedAt": datetime.now(timezone.utc).isoformat()} for item in turn.decisions],
        )
        for kind, detail in turn.followups:
            await asyncio.to_thread(self.service.add_followup, call, kind, detail)

    async def _speak(self, tokens: list[str], generation: int) -> None:
        self._spoken_so_far = ""
        for index, token in enumerate(tokens):
            if generation != self._generation:
                return
            await self._send_message({"type": "text", "token": token, "last": index == len(tokens) - 1})
            self._spoken_so_far += token
            await asyncio.sleep(self.token_delay)

    async def _transfers_left(self) -> bool:
        assert self.call_id is not None
        call = await asyncio.to_thread(self.service.store.call, self.call_id)
        limit = self.service.spec["defaults"]["maxTransferAttempts"]
        return call is not None and call.transfer_attempts < limit

    # MARK: Ending, transferring

    async def _transfer(self) -> None:
        assert self.call_id is not None
        call = await asyncio.to_thread(self.service.store.call, self.call_id)
        attempt = (call.transfer_attempts if call else 0) + 1
        applied = await asyncio.to_thread(self.service.apply, self.call_id, Event("secretary.transferRequested", event_id=f"transfer-request:{self.call_id}:{attempt}"))
        if applied.result.disposition == APPLIED and "endRelayWithHandoff" in applied.effects:
            handoff = json.dumps({"reasonCode": "owner-transfer", "callReference": self.call_id}, separators=(",", ":"))
            await self._send_message({"type": "end", "handoffData": handoff})
            self._ending = True
            return
        # The state machine refused (for example the limit was reached): say so and carry on taking a message.
        await self._note("transfer.refused", applied.result.detail)
        await self._send_message({"type": "text", "token": ScriptedSecretary.PHRASES["no_transfer"], "last": True})

    async def _conclude(self) -> None:
        assert self.call_id is not None
        applied = await asyncio.to_thread(self.service.apply, self.call_id, Event("secretary.concluded", event_id=f"secretary-concluded:{self.call_id}"))
        if applied.result.disposition == APPLIED and "speakGoodbyeAndHangUp" in applied.effects:
            await self._send_message({"type": "end"})
            self._ending = True

    async def say_goodbye_and_end(self) -> None:
        """For when the conversation reaches its maximum length: finish politely, then end."""
        await self._cancel_reply()
        self._generation += 1
        await self._send_message({"type": "text", "token": ScriptedSecretary.PHRASES["goodbye_limit"], "last": True})
        await self._send_message({"type": "end"})
        self._ending = True

    # MARK: Housekeeping

    async def _note(self, name: str, detail: str) -> None:
        assert self.call_id is not None
        log(logger, logging.WARNING, name, call_id=self.call_id, detail=detail)
        await asyncio.to_thread(self.service.note, self.call_id, name, detail)

    async def _persist(self) -> None:
        if self.call_id and self.context:
            await asyncio.to_thread(self.service.save_conversation, self.call_id, self.context.to_dict())

    async def _cancel_reply(self) -> None:
        task, self._reply = self._reply, None
        if task is None or task.done() or task is asyncio.current_task():
            return
        if not self._committing:
            task.cancel()
        try:
            await task  # a reply that is saving what the caller said finishes that, then skips speaking
        except asyncio.CancelledError:
            pass

    async def close(self) -> None:
        self._generation += 1
        await self._cancel_reply()
        await self._persist()
