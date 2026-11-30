"""The Telephone Secretary Profile: the only personal information the gateway may use on a call.

The customer chooses what goes in it. Each item names its owner (the profile's customer), the
permission scope the customer granted, a version, when it was last changed, an optional expiry and
whether it has been revoked. A revoked or expired item, a revoked or expired profile, and a deleted
profile all mean the same thing to the secretary: that knowledge does not exist. Nothing else of the
customer's (memory, contacts, calendar, email, conversations) ever reaches the gateway.
"""

from __future__ import annotations

import re
import uuid
from datetime import datetime, timezone
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator

from .errors import GatewayError
from .store import Store

ItemKind = Literal[
    "preferredName", "greeting", "workingHours", "professionalInformation", "frequentQuestion",
    "schedulingPreference", "priorityContactRule", "interruptionPreference", "callbackPreference", "availability",
]
SCOPE = "telephoneSecretary"


class ProfileItem(BaseModel):
    model_config = ConfigDict(extra="forbid")

    id: uuid.UUID
    kind: ItemKind
    scope: Literal["telephoneSecretary"]
    version: int = Field(ge=1)
    updatedAt: datetime
    revoked: bool
    value: str = Field(max_length=2000)
    expiresAt: datetime | None = None

    @field_validator("value")
    @classmethod
    def _no_card_numbers(cls, value: str) -> str:
        if _contains_card_number(value):
            raise ValueError("a payment card number must not be placed in the telephone profile")
        return value.strip()


class TelephoneProfile(BaseModel):
    model_config = ConfigDict(extra="forbid")

    customerId: str
    version: int = Field(ge=1)
    updatedAt: datetime
    revoked: bool
    items: list[ProfileItem] = Field(max_length=200)
    expiresAt: datetime | None = None

    @model_validator(mode="after")
    def _unique_ids(self) -> "TelephoneProfile":
        ids = [item.id for item in self.items]
        if len(ids) != len(set(ids)):
            raise ValueError("profile item ids must be unique")
        return self


def _contains_card_number(text: str) -> bool:
    for match in re.finditer(r"(?:\d[ -]?){13,19}", text):
        digits = re.sub(r"\D", "", match.group(0))
        if 13 <= len(digits) <= 19 and _luhn(digits):
            return True
    return False


def _luhn(digits: str) -> bool:
    total = 0
    for index, char in enumerate(reversed(digits)):
        number = int(char)
        if index % 2 == 1:
            number *= 2
            number -= 9 if number > 9 else 0
        total += number
    return total % 10 == 0


def _aware(moment: datetime) -> datetime:
    return moment if moment.tzinfo else moment.replace(tzinfo=timezone.utc)


class ProfileView:
    """What the secretary may use right now: only items that are in scope, unrevoked and unexpired."""

    def __init__(self, items: list[ProfileItem] | None = None, reason: str = ""):
        self.items = items or []
        #: Why nothing is available, when nothing is ("no profile", "revoked", "expired"); empty otherwise.
        self.reason = reason

    def all(self, kind: str) -> list[ProfileItem]:
        return [item for item in self.items if item.kind == kind]

    def first(self, kind: str) -> str | None:
        found = self.all(kind)
        return found[0].value if found else None

    @property
    def owner_name(self) -> str | None:
        return self.first("preferredName")

    @property
    def is_empty(self) -> bool:
        return not self.items


def active_view(profile: TelephoneProfile | None, now: datetime) -> ProfileView:
    if profile is None:
        return ProfileView(reason="no profile")
    if profile.revoked:
        return ProfileView(reason="profile revoked")
    if profile.expiresAt is not None and _aware(profile.expiresAt) <= now:
        return ProfileView(reason="profile expired")
    usable = [
        item for item in profile.items
        if not item.revoked and item.scope == SCOPE and (item.expiresAt is None or _aware(item.expiresAt) > now)
    ]
    return ProfileView(usable)


class ProfileService:
    def __init__(self, store: Store):
        self.store = store

    def get(self, customer_id: str) -> TelephoneProfile | None:
        row = self.store.profile(customer_id)
        return None if row is None else TelephoneProfile.model_validate(row["body"])

    def view(self, customer_id: str, now: datetime) -> ProfileView:
        return active_view(self.get(customer_id), now)

    def replace(self, customer_id: str, incoming: TelephoneProfile, now: datetime) -> TelephoneProfile:
        """Stores the profile. The owner is the verified customer, whatever the body says; an older version is refused."""
        if incoming.customerId != customer_id:
            raise GatewayError("forbidden", "authorization", "the profile belongs to a different customer than the one signed in")
        with self.store.transaction():
            existing = self.get(customer_id)
            if existing is not None:
                if incoming.version < existing.version:
                    raise GatewayError("version_conflict", "storage", f"the stored profile is at version {existing.version}; this device has version {incoming.version}, so it cannot replace it")
                if incoming.version == existing.version:
                    if incoming.model_dump(mode="json", exclude={"updatedAt"}) == existing.model_dump(mode="json", exclude={"updatedAt"}):
                        return existing
                    raise GatewayError("version_conflict", "storage", f"version {existing.version} is already stored with different content; increase the version to replace it")
            stored = incoming.model_copy(update={"updatedAt": now})
            self.store.put_profile(customer_id, stored.version, now.timestamp(), stored.model_dump(mode="json"))
            return stored

    def delete(self, customer_id: str) -> bool:
        return self.store.delete_profile(customer_id)
