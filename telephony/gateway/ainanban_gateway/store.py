"""Persistence: every call, its audit trail, its deadlines and the customer's profile survive a restart.

SQLite in write-ahead mode, one connection guarded by a lock. Operations are short and are called
from worker threads (or `asyncio.to_thread`), never directly on the event loop. Timestamps are
Unix seconds (UTC). Schema changes are numbered migrations; the gateway refuses a database written
by a newer version rather than guess at it.

What is kept for a call is what the owner needs afterwards (state, transfer outcome, category,
summary, follow-ups, a short audit trail) and not what was said: the in-progress conversation lives in
`conversation` only while the call is open and is erased when the record is finalized.
"""

from __future__ import annotations

import json
import sqlite3
import threading
from contextlib import contextmanager
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterator

MIGRATIONS: list[str] = [
    # 1
    """
    CREATE TABLE customers (
        id TEXT PRIMARY KEY,
        screening TEXT NOT NULL DEFAULT 'on' CHECK (screening IN ('on','paused')),
        suspended INTEGER NOT NULL DEFAULT 0,
        minutes_limit INTEGER,
        minutes_used REAL NOT NULL DEFAULT 0
    );
    CREATE TABLE numbers (e164 TEXT PRIMARY KEY, customer_id TEXT NOT NULL REFERENCES customers(id));
    CREATE TABLE calls (
        id TEXT PRIMARY KEY,
        customer_id TEXT NOT NULL REFERENCES customers(id),
        provider_call_id TEXT UNIQUE,
        caller_number TEXT,
        caller_name TEXT,
        state TEXT NOT NULL,
        transfer TEXT NOT NULL,
        transfer_attempts INTEGER NOT NULL DEFAULT 0,
        handoff_confirmed INTEGER NOT NULL DEFAULT 0,
        is_test INTEGER NOT NULL DEFAULT 0,
        started_at REAL NOT NULL,
        ended_at REAL,
        duration_seconds INTEGER,
        category TEXT NOT NULL DEFAULT 'undetermined',
        summary TEXT,
        information_used TEXT NOT NULL DEFAULT '[]',
        actions_proposed TEXT NOT NULL DEFAULT '[]',
        actions_completed TEXT NOT NULL DEFAULT '[]',
        permission_decisions TEXT NOT NULL DEFAULT '[]',
        conversation TEXT
    );
    CREATE INDEX calls_by_customer ON calls (customer_id, started_at DESC);
    CREATE TABLE events (
        seq INTEGER PRIMARY KEY AUTOINCREMENT,
        call_id TEXT NOT NULL REFERENCES calls(id) ON DELETE CASCADE,
        at REAL NOT NULL,
        name TEXT NOT NULL,
        outcome TEXT,
        event_id TEXT,
        disposition TEXT NOT NULL,
        state_after TEXT NOT NULL,
        detail TEXT NOT NULL DEFAULT ''
    );
    CREATE INDEX events_by_call ON events (call_id, seq);
    CREATE TABLE deadlines (
        call_id TEXT NOT NULL REFERENCES calls(id) ON DELETE CASCADE,
        kind TEXT NOT NULL,
        due_at REAL NOT NULL,
        PRIMARY KEY (call_id, kind)
    );
    CREATE TABLE followups (
        id TEXT PRIMARY KEY,
        call_id TEXT NOT NULL REFERENCES calls(id) ON DELETE CASCADE,
        customer_id TEXT NOT NULL,
        kind TEXT NOT NULL CHECK (kind IN ('message','callback','schedulingRequest')),
        status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','done','dismissed')),
        detail TEXT NOT NULL,
        created_at REAL NOT NULL
    );
    CREATE TABLE profiles (
        customer_id TEXT PRIMARY KEY REFERENCES customers(id),
        version INTEGER NOT NULL,
        updated_at REAL NOT NULL,
        body TEXT NOT NULL
    );
    CREATE TABLE idempotency (
        customer_id TEXT NOT NULL,
        key TEXT NOT NULL,
        fingerprint TEXT NOT NULL,
        status INTEGER NOT NULL,
        response TEXT NOT NULL,
        created_at REAL NOT NULL,
        PRIMARY KEY (customer_id, key)
    );
    CREATE TABLE webhooks (dedupe_key TEXT PRIMARY KEY, response TEXT, received_at REAL NOT NULL);
    """,
]


class StoreError(Exception):
    """The database could not do what was asked. Carries the SQLite error text unchanged."""


@dataclass
class Customer:
    id: str
    screening: str = "on"
    suspended: bool = False
    minutes_limit: int | None = None
    minutes_used: float = 0.0


@dataclass
class Call:
    id: str
    customer_id: str
    provider_call_id: str | None
    state: str
    transfer: str
    started_at: float
    transfer_attempts: int = 0
    handoff_confirmed: bool = False
    caller_number: str | None = None
    caller_name: str | None = None
    is_test: bool = False
    ended_at: float | None = None
    duration_seconds: int | None = None
    category: str = "undetermined"
    summary: str | None = None
    information_used: list[str] = field(default_factory=list)
    actions_proposed: list[str] = field(default_factory=list)
    actions_completed: list[str] = field(default_factory=list)
    permission_decisions: list[dict] = field(default_factory=list)
    conversation: dict | None = None


@dataclass
class FollowUp:
    id: str
    call_id: str
    customer_id: str
    kind: str
    status: str
    detail: str
    created_at: float


_JSON_COLUMNS = ("information_used", "actions_proposed", "actions_completed", "permission_decisions")
_CALL_COLUMNS = (
    "id customer_id provider_call_id caller_number caller_name state transfer transfer_attempts handoff_confirmed is_test "
    "started_at ended_at duration_seconds category summary information_used actions_proposed actions_completed "
    "permission_decisions conversation"
).split()


class Store:
    def __init__(self, path: str | Path = ":memory:"):
        self._lock = threading.RLock()
        try:
            if str(path) != ":memory:":
                Path(path).parent.mkdir(parents=True, exist_ok=True)
            self._db = sqlite3.connect(str(path), check_same_thread=False, isolation_level=None)
            self._db.row_factory = sqlite3.Row
            self._db.execute("PRAGMA foreign_keys = ON")
            if str(path) != ":memory:":
                self._db.execute("PRAGMA journal_mode = WAL")
            self._migrate()
        except sqlite3.Error as error:
            raise StoreError(f"could not open the database at {path}: {error}") from error

    def close(self) -> None:
        with self._lock:
            self._db.close()

    # MARK: Schema

    def _migrate(self) -> None:
        with self._lock:
            self._db.execute("CREATE TABLE IF NOT EXISTS schema_version (version INTEGER NOT NULL)")
            row = self._db.execute("SELECT MAX(version) AS v FROM schema_version").fetchone()
            current = row["v"] or 0
            if current > len(MIGRATIONS):
                raise StoreError(f"the database is at schema {current}, newer than this gateway understands ({len(MIGRATIONS)}); refusing to use it")
            for number in range(current + 1, len(MIGRATIONS) + 1):
                self._db.execute("BEGIN IMMEDIATE")
                try:
                    for statement in MIGRATIONS[number - 1].split(";"):
                        if statement.strip():
                            self._db.execute(statement)
                    self._db.execute("INSERT INTO schema_version (version) VALUES (?)", (number,))
                    self._db.execute("COMMIT")
                except sqlite3.Error:
                    self._db.execute("ROLLBACK")
                    raise

    def schema_version(self) -> int:
        with self._lock:
            return self._db.execute("SELECT MAX(version) AS v FROM schema_version").fetchone()["v"]

    def ping(self) -> None:
        """Raises `StoreError` with the database's own message when it cannot answer."""
        try:
            with self._lock:
                self._db.execute("SELECT 1").fetchone()
        except sqlite3.Error as error:
            raise StoreError(str(error)) from error

    @contextmanager
    def transaction(self) -> Iterator[None]:
        """Everything inside commits together or not at all. Re-entrant."""
        with self._lock:
            if self._db.in_transaction:
                yield
                return
            self._db.execute("BEGIN IMMEDIATE")
            try:
                yield
            except BaseException:
                self._db.execute("ROLLBACK")
                raise
            else:
                self._db.execute("COMMIT")

    # MARK: Customers and numbers

    def ensure_customer(self, customer_id: str, *, screening: str = "on", suspended: bool = False, minutes_limit: int | None = None) -> None:
        with self._lock:
            self._db.execute(
                "INSERT INTO customers (id, screening, suspended, minutes_limit) VALUES (?,?,?,?) "
                "ON CONFLICT(id) DO UPDATE SET screening=excluded.screening, suspended=excluded.suspended, minutes_limit=excluded.minutes_limit",
                (customer_id, screening, int(suspended), minutes_limit),
            )

    def customer(self, customer_id: str) -> Customer | None:
        with self._lock:
            row = self._db.execute("SELECT * FROM customers WHERE id = ?", (customer_id,)).fetchone()
        return None if row is None else Customer(row["id"], row["screening"], bool(row["suspended"]), row["minutes_limit"], row["minutes_used"])

    def add_usage_minutes(self, customer_id: str, minutes: float) -> None:
        with self._lock:
            self._db.execute("UPDATE customers SET minutes_used = minutes_used + ? WHERE id = ?", (minutes, customer_id))

    def assign_number(self, e164: str, customer_id: str) -> None:
        with self._lock:
            self.ensure_customer_exists(customer_id)
            self._db.execute("INSERT INTO numbers (e164, customer_id) VALUES (?,?) ON CONFLICT(e164) DO UPDATE SET customer_id=excluded.customer_id", (e164, customer_id))

    def ensure_customer_exists(self, customer_id: str) -> None:
        with self._lock:
            self._db.execute("INSERT OR IGNORE INTO customers (id) VALUES (?)", (customer_id,))

    def customer_for_number(self, e164: str) -> str | None:
        with self._lock:
            row = self._db.execute("SELECT customer_id FROM numbers WHERE e164 = ?", (e164,)).fetchone()
        return row["customer_id"] if row else None

    # MARK: Calls

    def create_call(self, call: Call) -> tuple[Call, bool]:
        """Inserts the call, or returns the one already recorded for the same provider call id."""
        with self._lock:
            if call.provider_call_id is not None:
                existing = self.call_by_provider_id(call.provider_call_id)
                if existing is not None:
                    return existing, False
            self._db.execute(
                f"INSERT INTO calls ({', '.join(_CALL_COLUMNS)}) VALUES ({', '.join('?' * len(_CALL_COLUMNS))})",
                self._call_values(call),
            )
        return call, True

    def call(self, call_id: str) -> Call | None:
        with self._lock:
            row = self._db.execute("SELECT * FROM calls WHERE id = ?", (call_id,)).fetchone()
        return None if row is None else self._call(row)

    def call_by_provider_id(self, provider_call_id: str) -> Call | None:
        with self._lock:
            row = self._db.execute("SELECT * FROM calls WHERE provider_call_id = ?", (provider_call_id,)).fetchone()
        return None if row is None else self._call(row)

    def calls_for_customer(self, customer_id: str, *, limit: int = 25, before: tuple[float, str] | None = None) -> list[Call]:
        with self._lock:
            if before is None:
                rows = self._db.execute("SELECT * FROM calls WHERE customer_id = ? ORDER BY started_at DESC, id DESC LIMIT ?", (customer_id, limit)).fetchall()
            else:
                rows = self._db.execute(
                    "SELECT * FROM calls WHERE customer_id = ? AND (started_at < ? OR (started_at = ? AND id < ?)) ORDER BY started_at DESC, id DESC LIMIT ?",
                    (customer_id, before[0], before[0], before[1], limit),
                ).fetchall()
        return [self._call(row) for row in rows]

    def open_calls(self, terminal_states: set[str]) -> list[Call]:
        with self._lock:
            marks = ",".join("?" * len(terminal_states))
            rows = self._db.execute(f"SELECT * FROM calls WHERE state NOT IN ({marks}) ORDER BY started_at", tuple(terminal_states)).fetchall()
        return [self._call(row) for row in rows]

    def save_call(self, call: Call) -> None:
        values = self._call_values(call)
        with self._lock:
            assignments = ", ".join(f"{column} = ?" for column in _CALL_COLUMNS[1:])
            self._db.execute(f"UPDATE calls SET {assignments} WHERE id = ?", (*values[1:], call.id))

    def delete_call(self, customer_id: str, call_id: str) -> bool:
        with self._lock:
            cursor = self._db.execute("DELETE FROM calls WHERE id = ? AND customer_id = ?", (call_id, customer_id))
            return cursor.rowcount > 0

    @staticmethod
    def _call_values(call: Call) -> tuple:
        return (
            call.id, call.customer_id, call.provider_call_id, call.caller_number, call.caller_name, call.state, call.transfer,
            call.transfer_attempts, int(call.handoff_confirmed), int(call.is_test), call.started_at, call.ended_at,
            call.duration_seconds, call.category, call.summary,
            json.dumps(call.information_used), json.dumps(call.actions_proposed), json.dumps(call.actions_completed),
            json.dumps(call.permission_decisions), None if call.conversation is None else json.dumps(call.conversation),
        )

    @staticmethod
    def _call(row: sqlite3.Row) -> Call:
        data = dict(row)
        for column in _JSON_COLUMNS:
            data[column] = json.loads(data[column])
        data["conversation"] = None if data["conversation"] is None else json.loads(data["conversation"])
        data["handoff_confirmed"] = bool(data["handoff_confirmed"])
        data["is_test"] = bool(data["is_test"])
        return Call(**data)

    # MARK: Audit trail

    def append_event(self, call_id: str, *, at: float, name: str, outcome: str | None, event_id: str | None, disposition: str, state_after: str, detail: str) -> None:
        with self._lock:
            self._db.execute(
                "INSERT INTO events (call_id, at, name, outcome, event_id, disposition, state_after, detail) VALUES (?,?,?,?,?,?,?,?)",
                (call_id, at, name, outcome, event_id, disposition, state_after, detail),
            )

    def events(self, call_id: str) -> list[dict]:
        with self._lock:
            return [dict(row) for row in self._db.execute("SELECT * FROM events WHERE call_id = ? ORDER BY seq", (call_id,)).fetchall()]

    def seen_event_ids(self, call_id: str, limit: int = 1024) -> list[str]:
        with self._lock:
            rows = self._db.execute(
                "SELECT event_id FROM events WHERE call_id = ? AND event_id IS NOT NULL ORDER BY seq DESC LIMIT ?", (call_id, limit)
            ).fetchall()
        return [row["event_id"] for row in reversed(rows)]

    # MARK: Deadlines

    def set_deadline(self, call_id: str, kind: str, due_at: float) -> None:
        with self._lock:
            self._db.execute(
                "INSERT INTO deadlines (call_id, kind, due_at) VALUES (?,?,?) ON CONFLICT(call_id, kind) DO UPDATE SET due_at=excluded.due_at",
                (call_id, kind, due_at),
            )

    def clear_deadlines(self, call_id: str, kinds: tuple[str, ...] | None = None) -> None:
        with self._lock:
            if kinds is None:
                self._db.execute("DELETE FROM deadlines WHERE call_id = ?", (call_id,))
            else:
                marks = ",".join("?" * len(kinds))
                self._db.execute(f"DELETE FROM deadlines WHERE call_id = ? AND kind IN ({marks})", (call_id, *kinds))

    def deadlines(self, call_id: str) -> dict[str, float]:
        with self._lock:
            return {row["kind"]: row["due_at"] for row in self._db.execute("SELECT kind, due_at FROM deadlines WHERE call_id = ?", (call_id,)).fetchall()}

    def due_deadlines(self, now: float) -> list[tuple[str, str, float]]:
        with self._lock:
            rows = self._db.execute("SELECT call_id, kind, due_at FROM deadlines WHERE due_at <= ? ORDER BY due_at", (now,)).fetchall()
        return [(row["call_id"], row["kind"], row["due_at"]) for row in rows]

    # MARK: Follow-ups

    def add_followup(self, followup: FollowUp) -> None:
        with self._lock:
            self._db.execute(
                "INSERT INTO followups (id, call_id, customer_id, kind, status, detail, created_at) VALUES (?,?,?,?,?,?,?)",
                (followup.id, followup.call_id, followup.customer_id, followup.kind, followup.status, followup.detail, followup.created_at),
            )

    def followups(self, call_id: str) -> list[FollowUp]:
        with self._lock:
            rows = self._db.execute("SELECT * FROM followups WHERE call_id = ? ORDER BY created_at, id", (call_id,)).fetchall()
        return [FollowUp(**dict(row)) for row in rows]

    # MARK: Profiles

    def profile(self, customer_id: str) -> dict | None:
        with self._lock:
            row = self._db.execute("SELECT * FROM profiles WHERE customer_id = ?", (customer_id,)).fetchone()
        return None if row is None else {"version": row["version"], "updatedAt": row["updated_at"], "body": json.loads(row["body"])}

    def put_profile(self, customer_id: str, version: int, updated_at: float, body: dict) -> None:
        with self._lock:
            self.ensure_customer_exists(customer_id)
            self._db.execute(
                "INSERT INTO profiles (customer_id, version, updated_at, body) VALUES (?,?,?,?) "
                "ON CONFLICT(customer_id) DO UPDATE SET version=excluded.version, updated_at=excluded.updated_at, body=excluded.body",
                (customer_id, version, updated_at, json.dumps(body)),
            )

    def delete_profile(self, customer_id: str) -> bool:
        with self._lock:
            return self._db.execute("DELETE FROM profiles WHERE customer_id = ?", (customer_id,)).rowcount > 0

    # MARK: Idempotency and webhook de-duplication

    def idempotent_response(self, customer_id: str, key: str) -> dict | None:
        with self._lock:
            row = self._db.execute("SELECT * FROM idempotency WHERE customer_id = ? AND key = ?", (customer_id, key)).fetchone()
        return None if row is None else {"fingerprint": row["fingerprint"], "status": row["status"], "response": json.loads(row["response"]), "createdAt": row["created_at"]}

    def remember_response(self, customer_id: str, key: str, fingerprint: str, status: int, response: dict, now: float) -> None:
        with self._lock:
            self._db.execute(
                "INSERT OR REPLACE INTO idempotency (customer_id, key, fingerprint, status, response, created_at) VALUES (?,?,?,?,?,?)",
                (customer_id, key, fingerprint, status, json.dumps(response), now),
            )

    def purge_idempotency(self, older_than: float) -> int:
        with self._lock:
            return self._db.execute("DELETE FROM idempotency WHERE created_at < ?", (older_than,)).rowcount

    def webhook(self, dedupe_key: str) -> dict | None:
        with self._lock:
            row = self._db.execute("SELECT * FROM webhooks WHERE dedupe_key = ?", (dedupe_key,)).fetchone()
        return None if row is None else {"response": row["response"], "receivedAt": row["received_at"]}

    def remember_webhook(self, dedupe_key: str, response: str | None, now: float) -> bool:
        """True when this is the first time the key was seen."""
        with self._lock:
            return self._db.execute("INSERT OR IGNORE INTO webhooks (dedupe_key, response, received_at) VALUES (?,?,?)", (dedupe_key, response, now)).rowcount > 0
