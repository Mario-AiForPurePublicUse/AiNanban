"""The telephone secretary: what is said to a caller, and what is decided about what they ask.

The secretary is a separate component behind `TelephoneIntelligence`, independent of the telephone
provider and of whichever hosted model may one day be plugged in. The only implementation built is
`ScriptedSecretary`: a deterministic script with simple keyword rules. It is **not a language model**,
it understands very little, and it is also the fixed script the design falls back to when a hosted
model is unavailable ("the secretary takes a message from a fixed script; no other model is used").

Rules that hold for every implementation, and are enforced around it in `relay.py` and tested:

- the model (or script) proposes; deterministic code decides. Each proposal is recorded as a
  `PermissionDecision` (`allowed`, `requiresApproval`, `denied`) with its reason;
- only information from the customer's active Telephone Secretary Profile is ever shared;
- nothing is confirmed that was not verified: a meeting request becomes a pending request for the
  owner, never an appointment; a callback is a note, never a promise;
- caller ID and the name a caller gives are recorded as presented, never as verified identity;
- the secretary never asks for passwords, verification codes, card or account numbers, and never
  makes a financial, legal or contractual commitment.
"""

from __future__ import annotations

import re
from dataclasses import asdict, dataclass, field
from typing import Protocol

from .profile import ProfileView

MAX_HISTORY = 40

CATEGORIES = (
    "generalInformation", "meetingRequest", "callbackRequest", "messageForOwner",
    "directConversationRequest", "suspiciousOrUnknown", "undetermined",
)


@dataclass
class ConversationContext:
    """Everything the secretary needs to continue a call, and all that is kept while it is open."""

    call_id: str
    stage: str = "need_name"          # need_name | need_callback | confirm | closing
    caller_name: str | None = None
    reason: str | None = None
    callback: str | None = None
    category: str = "undetermined"
    resumed_after_failed_transfer: bool = False
    history: list[dict] = field(default_factory=list)   # {"role": "caller"|"secretary", "text": str}
    turns: int = 0

    def remember(self, role: str, text: str) -> None:
        self.history.append({"role": role, "text": text})
        del self.history[:-MAX_HISTORY]

    def to_dict(self) -> dict:
        return asdict(self)

    @classmethod
    def from_dict(cls, data: dict) -> "ConversationContext":
        known = {name for name in cls.__dataclass_fields__}
        return cls(**{key: value for key, value in data.items() if key in known})


@dataclass
class Turn:
    """The secretary's answer to one thing the caller said."""

    tokens: list[str]
    category: str | None = None
    caller_name: str | None = None
    decisions: list[dict] = field(default_factory=list)
    information_used: list[str] = field(default_factory=list)
    followups: list[tuple[str, str]] = field(default_factory=list)   # (kind, detail)
    actions_proposed: list[str] = field(default_factory=list)
    actions_completed: list[str] = field(default_factory=list)
    summary: str | None = None
    end_call: bool = False
    transfer: bool = False

    @property
    def text(self) -> str:
        return "".join(self.tokens)


class TelephoneIntelligence(Protocol):
    async def reply(self, context: ConversationContext, profile: ProfileView, caller_text: str, *, transfer_available: bool) -> Turn:
        """Answers one utterance. Raises when the underlying model is unavailable; the caller then
        continues with the fixed script."""


def decision(action: str, outcome: str, reason: str) -> dict:
    assert outcome in ("allowed", "requiresApproval", "denied")
    return {"action": action, "decision": outcome, "reason": reason}


# MARK: The script

_SUSPICIOUS = re.compile(
    r"gift\s*card|wire\s*transfer|western\s*union|verification\s*code|one[- ]time\s*(code|password)|\birs\b|arrest|warrant|"
    r"social\s*security|bank\s*account|password|your\s*computer|lottery|crypto|bitcoin|\bprize\b|refund\s*department|\bssn\b",
    re.IGNORECASE,
)
_EMERGENCY = re.compile(r"emergenc|ambulance|\bpolice\b|\bfire\b|bleeding|heart\s*attack|can'?t\s*breathe|overdose|suicid", re.IGNORECASE)
_MEETING = re.compile(r"meeting|appointment|schedule|reschedul|\bbook\b|set\s*up\s*a\s*(call|time)|available\s*(on|at|tomorrow|next|this)", re.IGNORECASE)
_CALLBACK = re.compile(r"call\s*(me\s*)?back|return\s*(my|the)\s*call|have\s*(him|her|them)\s*call", re.IGNORECASE)
_MESSAGE = re.compile(r"leave\s*a\s*message|take\s*a\s*message|message\s*for|tell\s*(him|her|them)|let\s*(him|her|them)\s*know", re.IGNORECASE)
_DIRECT = re.compile(r"speak\s*(to|with)|talk\s*(to|with)|put\s*me\s*through|connect\s*me|\burgent\b", re.IGNORECASE)
_INFO = re.compile(r"\bhours\b|open|close|what\s*time|when\s*(are|is|do|does)|where|address|available|\?$", re.IGNORECASE)
_NOT_A_NAME = r"(?!(?:about|regarding|a|an|the|for|to|in|my|your|not|urgent|important|calling|just|really|very|so|trying|looking|wondering|here|there|at|on)\b)"
_NAME = re.compile(r"(?:my\s*name\s*is|this\s*is|it'?s|i\s*am|i'?m)\s+" + _NOT_A_NAME + r"([A-Za-z][A-Za-z'’-]*(?:\s+[A-Za-z][A-Za-z'’-]*){0,2}?)(?=\s+(?:and|from|calling|with|about|regarding|i\b|i'|we\b)|[,.!?]|$)", re.IGNORECASE)
_DIGITS = re.compile(r"(?:\+?\d[\d\s().-]{5,}\d)")
_YES = re.compile(r"^\s*(yes|yeah|yep|correct|that'?s right|right|sure|ok|okay|please)\b", re.IGNORECASE)
_NO = re.compile(r"^\s*(no|nope|nah|wrong|incorrect|not really)\b", re.IGNORECASE)
_SKIP = re.compile(r"\b(no|skip|don'?t|do not|none|nothing)\b", re.IGNORECASE)


def classify(text: str) -> str:
    """A keyword guess at what the caller wants, most cautious category first."""
    if _SUSPICIOUS.search(text):
        return "suspiciousOrUnknown"
    if _MEETING.search(text):
        return "meetingRequest"
    if _CALLBACK.search(text):
        return "callbackRequest"
    if _MESSAGE.search(text):
        return "messageForOwner"
    if _DIRECT.search(text):
        return "directConversationRequest"
    if _INFO.search(text):
        return "generalInformation"
    return "undetermined"


_NOT_NAMES = {
    "mmm", "hmm", "um", "uh", "er", "hello", "hi", "hey", "yes", "no", "yeah", "yep", "nope", "ok", "okay", "what", "who", "sorry", "pardon",
    "please", "thanks", "thank", "good", "morning", "afternoon", "evening", "again", "repeat", "wait", "hold",
}


def extract_name(text: str, *, bare_allowed: bool) -> str | None:
    match = _NAME.search(text)
    if match:
        return _title(match.group(1))
    words = text.strip(" .!?,").split()
    if bare_allowed and 1 <= len(words) <= 3 and all(re.fullmatch(r"[A-Za-z'’-]+", word) and word.lower() not in _NOT_NAMES for word in words):
        return _title(" ".join(words))
    return None


def reason_without_introduction(text: str) -> str:
    """What the caller wants, with the "my name is …" part taken out when something else remains."""
    match = _NAME.search(text)
    if not match:
        return text
    rest = (text[: match.start()] + " " + text[match.end():]).strip()
    rest = re.sub(r"^[\s,.:;!-]*(?:(?:hi|hello|hey)\b[\s,.!]*)?(?:and\b[\s,]*)?", "", rest, flags=re.IGNORECASE).strip(" ,.;:-")
    return rest if len(rest.split()) >= 2 else text


def _title(name: str) -> str:
    return " ".join(part[:1].upper() + part[1:] for part in name.split())


def extract_number(text: str) -> str | None:
    match = _DIGITS.search(text)
    if not match:
        return None
    digits = re.sub(r"[^\d+]", "", match.group(0))
    return digits if sum(char.isdigit() for char in digits) >= 7 else None


def spoken_digits(number: str) -> str:
    return " ".join(char for char in number if char.isdigit() or char == "+").replace("+", "plus")


def _shorten(text: str, limit: int = 160) -> str:
    text = " ".join(text.split())
    return text if len(text) <= limit else text[: limit - 1].rstrip() + "…"


def _chunks(text: str) -> list[str]:
    """The reply in sentence-sized pieces, so it can be streamed and interrupted between them."""
    pieces = re.findall(r"[^.!?]+[.!?]?\s*", text)
    return [piece for piece in pieces if piece.strip()] or [text]


class ScriptedSecretary:
    """A fixed script: take the caller's name, what they want and a number, confirm it, and pass it on."""

    #: Every fixed phrase, so a test can check none of them asks for anything it must not.
    PHRASES = {
        "emergency": "I'm an AI secretary and I can't help with emergencies. Please hang up and call your local emergency number now.",
        "suspicious": "Thank you. I can't help with that, but I'll pass your message on. Goodbye.",
        "meeting": "I can't confirm a time on the phone, but I can pass your request on so they can reply. What number should they use?",
        "transfer": "One moment. I'll see whether they can take your call.",
        "no_transfer": "They aren't able to take calls right now. I can take a message. What number can they reach you on?",
        "no_information": "I don't have that information. I can take a message. What number can they reach you on?",
        "ask_number": "What number can they reach you on? You can say no if you'd rather not leave one.",
        "retry_number": "I didn't catch a number. Please say it slowly, or say no.",
        "retry_all": "Okay, let's start again. What is your name and what is your call about?",
        "closing": "Thank you. I've passed that on. Goodbye.",
        "need_more": "Sorry, I didn't catch that. What is your name and what is your call about?",
        "goodbye_failure": "I'm sorry, something went wrong on my side. Please try calling again later. Goodbye.",
        "goodbye_limit": "I'm sorry, I have to end the call now. I'll pass on what you've told me. Goodbye.",
    }

    async def reply(self, context: ConversationContext, profile: ProfileView, caller_text: str, *, transfer_available: bool) -> Turn:
        text = " ".join(caller_text.split())
        context.turns += 1

        if _EMERGENCY.search(text):
            return Turn(_chunks(self.PHRASES["emergency"]), category=context.category, end_call=True,
                        summary="The caller mentioned an emergency and was told to call the emergency number.",
                        decisions=[decision("shareInformation", "denied", "emergencies are not handled by the secretary")])

        if context.stage == "confirm":
            return self._confirm(context, text)
        if context.stage == "need_callback":
            return self._callback(context, profile, text)
        return self._first(context, profile, text, transfer_available)

    # MARK: Stages

    def _first(self, context: ConversationContext, profile: ProfileView, text: str, transfer_available: bool) -> Turn:
        category = classify(text)
        name = extract_name(text, bare_allowed=context.caller_name is None and category == "undetermined")
        if name:
            context.caller_name = name
        # What was said is the reason, unless all of it was just a name, or too little to be one.
        only_a_name = name is not None and category == "undetermined" and len(text.split()) <= 4
        reason = None if only_a_name else _shorten(reason_without_introduction(text))
        has_reason = category != "undetermined" or (reason is not None and len(reason.split()) >= 2)
        if has_reason:
            context.reason = reason
        if not has_reason and context.reason is None:
            if context.caller_name:
                return Turn(_chunks(f"Thanks {context.caller_name}. What is your call about?"), caller_name=context.caller_name)
            return Turn(_chunks(self.PHRASES["need_more"]))
        if category != "undetermined" or context.category == "undetermined":
            context.category = category

        if category == "suspiciousOrUnknown":
            context.stage = "closing"
            detail = f"Possible scam or sensitive request. The caller said: {_shorten(text, 120)}"
            return Turn(
                _chunks(self.PHRASES["suspicious"]), category=category, caller_name=context.caller_name, end_call=True,
                followups=[("message", detail)], actions_completed=["messageTaken"],
                decisions=[decision("takeMessage", "allowed", "any caller may leave a message"), decision("shareInformation", "denied", "the request looked like a scam, so nothing is shared")],
                summary=f"Flagged as suspicious or unknown. {detail}",
            )

        if category == "meetingRequest":
            context.stage = "need_callback"
            return Turn(
                _chunks(self.PHRASES["meeting"]), category=category, caller_name=context.caller_name,
                actions_proposed=["proposeAppointment"],
                decisions=[decision("proposeAppointment", "requiresApproval", "a meeting is only proposed to the owner, who confirms it; the secretary never books one")],
            )

        if category == "directConversationRequest":
            if transfer_available:
                return Turn(
                    _chunks(self.PHRASES["transfer"]), category=category, caller_name=context.caller_name, transfer=True,
                    actions_proposed=["transferCall"], decisions=[decision("transferCall", "allowed", "transfers are enabled and the limit has not been reached")],
                )
            context.stage = "need_callback"
            return Turn(
                _chunks(self.PHRASES["no_transfer"]), category=category, caller_name=context.caller_name,
                decisions=[decision("transferCall", "denied", "transfers to the owner's device are not available")],
            )

        if category == "generalInformation":
            return self._information(context, profile, text)

        # callback request, message for the owner, or not yet clear: take a message.
        context.stage = "need_callback"
        who = f"Thanks {context.caller_name}. " if context.caller_name else "Thanks. "
        return Turn(_chunks(who + "I'll pass that on. " + self.PHRASES["ask_number"]), category=category, caller_name=context.caller_name)

    def _information(self, context: ConversationContext, profile: ProfileView, text: str) -> Turn:
        """Answers a question only from what the customer authorized, otherwise offers to take a message."""
        context.stage = "need_callback"
        answer = self._answer_from_profile(profile, text)
        if answer is not None:
            value, kind = answer
            spoken = f"{value} If you'd like them to call you back, what number can they use?"
            return Turn(
                _chunks(spoken), category="generalInformation", caller_name=context.caller_name, information_used=[kind],
                decisions=[decision("shareInformation", "allowed", f"the customer authorized this {kind} item for telephone use")],
            )
        return Turn(
            _chunks(self.PHRASES["no_information"]), category="generalInformation", caller_name=context.caller_name,
            decisions=[decision("shareInformation", "denied", "no authorized profile item answers this")],
        )

    def _callback(self, context: ConversationContext, profile: ProfileView, text: str) -> Turn:
        number = extract_number(text)
        if number is None and classify(text) == "generalInformation":
            return self._information(context, profile, text)
        if number is None and not _SKIP.search(text):
            return Turn(_chunks(self.PHRASES["retry_number"]))
        context.callback = number
        context.stage = "confirm"
        name = context.caller_name or "the caller"
        about = f" about {context.reason}" if context.reason else ""
        number_part = f", and they can be reached on {spoken_digits(number)}" if number else ", with no number left"
        return Turn(_chunks(f"To confirm: a message from {name}{about}{number_part}. Is that right?"))

    def _confirm(self, context: ConversationContext, text: str) -> Turn:
        if _NO.match(text):
            context.stage = "need_name"
            context.caller_name = context.reason = context.callback = None
            return Turn(_chunks(self.PHRASES["retry_all"]))
        if not _YES.match(text):
            return Turn(_chunks("Sorry, was that right? Please say yes or no."))
        context.stage = "closing"
        name = context.caller_name or "an unnamed caller"
        detail = f"{name} (as given by the caller; not verified) left a message"
        if context.reason:
            detail += f": {context.reason}"
        followups = [("message", detail)]
        proposed = []
        if context.category == "meetingRequest":
            followups.append(("schedulingRequest", f"{name} asked for a meeting: {context.reason or 'no details given'}"))
        if context.callback:
            followups.append(("callback", f"Call {name} back on {context.callback} (the number as the caller gave it)"))
        summary = f"{name} called about {context.reason or 'an unspecified matter'}. " + (
            f"Asked to be called back on {context.callback}." if context.callback else "No number was left."
        )
        return Turn(
            _chunks(self.PHRASES["closing"]), category=context.category, caller_name=context.caller_name, end_call=True,
            followups=followups, actions_completed=["messageTaken"] + (["callbackNoted"] if context.callback else []),
            actions_proposed=proposed, summary=summary,
            decisions=[decision("takeMessage", "allowed", "any caller may leave a message")],
        )

    # MARK: Answers from the profile

    @staticmethod
    def _answer_from_profile(profile: ProfileView, text: str) -> tuple[str, str] | None:
        lowered = text.lower()
        wants_hours = re.search(r"\bhours\b|open|close|what\s*time|working", lowered)
        wants_availability = re.search(r"available|free|around|in\s*the\s*office", lowered)
        if wants_hours and (hours := profile.first("workingHours")):
            return f"Their working hours are: {hours}.", "workingHours"
        if wants_availability and (availability := profile.first("availability")):
            return f"About their availability: {availability}.", "availability"
        words = {word for word in re.findall(r"[a-z']{4,}", lowered)}
        for item in profile.all("frequentQuestion") + profile.all("professionalInformation"):
            overlap = words & {word for word in re.findall(r"[a-z']{4,}", item.value.lower())}
            if len(overlap) >= 2:
                return f"{item.value.rstrip('.')}.", item.kind
        return None


def greeting_for(profile: ProfileView, *, resumed_after_failed_transfer: bool = False) -> str:
    """The words the provider speaks first. They name the AI, and the owner only when the customer authorized a name."""
    if resumed_after_failed_transfer:
        return "I'm sorry, I couldn't reach them. May I take a message? What is your name and what is it about?"
    custom = profile.first("greeting")
    if custom:
        return custom
    owner = profile.owner_name
    who = f"{owner}'s AI secretary" if owner else "an AI secretary"
    return f"Hello, I'm {who}. May I have your name and the reason for your call?"
