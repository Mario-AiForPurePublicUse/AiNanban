# Permissions, tools and the action lifecycle

What the assistant may do, who decides, and what is recorded. Implemented in `AiNanBan/Secretary/Actions/` and tested in `PermissionEngineTests`, `ActionCenterTests`, `SecretaryToolTests` and `AvailabilityPlannerTests`. Related: [architecture](architecture.md) · [security](security.md) · [persistence](persistence.md) · [messaging](messaging.md).

## The pipeline

```
owner's words ─▶ model proposes <tool_call> ─▶ ToolRegistry (shape) ─▶ ActionValidator (meaning)
                                                                          │
            contact matches? ─▶ ask which one ◀── ambiguous               ▼
                                              duplicate? ─▶ show the existing action
                                                                          │
              real services supply the facts ─▶ PermissionEngine ─▶ Allowed / Requires approval / Denied
                                                                          │
              ActionRecord saved ─▶ (approval: digest-bound, 15 minutes, single use) ─▶ recheck ─▶
              state `executing` saved ─▶ service call ─▶ verify ─▶ evidence ─▶ completed / failed
```

The model only proposes. It supplies no fact about the world: availability, working hours, calendar access and contact matches come from the real services. A model reply never executes anything, a tool result is never fed back to the model, and text the owner did not type (a caller, an email, a document) cannot ask for an action.

## Who decides

`PermissionEngine.decide` is a pure function of five inputs: the action, where the request came from, whether an owner is signed in, the authority mode with the master switch and approval choices, and the verified facts. There is no clock, no model and no I/O in it, so every row below is a unit test. The first rule that applies wins.

| # | Condition | Decision |
| --- | --- | --- |
| 1 | No signed-in owner | **Denied** |
| 2 | Origin is `external` (caller, email, web page) | **Denied** |
| 3 | Origin is a partial voice transcript | **Denied**: nothing acts on words that can still change |
| 4 | The connector the action needs is not granted (calendar read needs full access, an event write needs write-only or full, Reminders, Contacts) | **Denied**, saying which permission is missing and how to give it |
| 5 | Independent action (origin `autonomous`) with the master switch off, or not in Proactive mode | **Denied** |
| 6 | Any read (`search_contacts`, `read_calendar`, `check_availability`, `read_reminders`, `retrieve_memory`) the owner asked for | **Allowed**: it changes nothing |
| 7 | `propose_memory` | **Requires approval** in every mode: it is only remembered once confirmed |
| 8 | A write the owner asked for, Restricted mode | **Requires approval** |
| 9 | Reminder, commitment or callback note, Balanced or Proactive | **Allowed**: low risk and reversible |
| 10 | Event, Balanced or Proactive | **Allowed** only when the calendar is writable, the owner has not required approval for accepting appointments, availability is verified free, and the time is inside working hours. Otherwise **Requires approval** (no calendar view, a conflict, or outside working hours) or **Denied** (calendar not writable) |

Origins are `ownerTyped`, `ownerVoiceFinal`, `ownerVoicePartial`, `external` and `autonomous`. Speech that has been finalised is treated as the owner's words, never as an approval: approval is a tap on a card.

| | Restricted | Balanced | Proactive |
| --- | --- | --- | --- |
| Reads the owner asks for | Allowed | Allowed | Allowed |
| Reminders, commitments, callback notes | Approval | Allowed | Allowed |
| Events | Approval | Allowed when free, in working hours and not set to require approval; otherwise approval | Same as Balanced |
| Remember something | Approval | Approval | Approval |
| Acting on its own (no request) | Denied | Denied | Allowed for routine reads and writes, with the master switch on |

The first mode the app uses is Restricted with every approval switched on.

## Tools

Defined once in `SecretaryTools.definitions`; the model is shown them in its prompt, and anything else is rejected with its reason (unknown tool, unknown or missing argument, wrong type, too long, more than three calls in a reply, an unclosed call).

| Tool | Arguments (required in bold) | Kind | Needs |
| --- | --- | --- | --- |
| `search_contacts` | **query** (≤ 80) | read | Contacts |
| `read_calendar` | **start**, **end** | read | Calendar, full access |
| `check_availability` | **start**, **end**, **duration_minutes** (5–480) | read | Calendar, full access |
| `create_event` | **title** (≤ 120), **start**, **duration_minutes** (5–1440), all_day, calendar, location | write | Calendar, write-only or full |
| `read_reminders` | due_before, list | read | Reminders |
| `create_reminder` | **title**, due, list, notes | write | Reminders |
| `retrieve_memory` | **query** | read | none |
| `propose_memory` | **text** (≤ 300), category | write (needs confirmation) | none |
| `create_commitment` | **description** (≤ 200), contact, due | write | none |
| `request_callback` | **name**, phone, note, when | write | none |

Dates are ISO 8601 with an explicit offset. The offset must be the owner's time zone's offset on that day, so "3pm" cannot be silently misread: a time in another offset (for example UTC) is not accepted and the owner is asked. All-day events start at midnight. Times in the past, absurdly far ahead (more than two years) or ranges longer than the limit become a question.

## The action record and its states

Every proposal is saved as an `ActionRecord` before anything is done, bound to the exact parameters, the account, the origin and the permission version (a digest of authority mode, master switch, approvals and granted access). If any of those change, an earlier approval no longer applies.

```
proposed ─▶ awaitingApproval ─▶ approved ─▶ executing ─▶ completed
   │             │                  │           ├──────▶ failed
   │             └▶ denied/cancelled└▶ …       └──────▶ outcomeUncertain ─▶ awaitingReconciliation ─▶ completed / failed / cancelled
   └▶ approved (allowed) / denied / failed
```

Only the legal moves in `ActionState.transitions` are possible; anything else is refused as a defect.

- **Approval** is a digest of the action's parameters, valid for 15 minutes, used once. A changed action needs a new approval. Declining, expiring and superseding are recorded.
- **Recheck.** Just before a write, the action is checked again against the live calendar (availability, working hours, conflicts), because things change between asking and approving.
- **Persist before execute.** The state `executing` is saved before the service is called, so a crash cannot leave an action that may have happened looking like it never started.
- **Idempotency.** An identical in-flight proposal returns the existing action instead of a second one. Regenerating an answer therefore cannot repeat an action.
- **Evidence.** A write is `completed` only after it is read back from the service (an event found on the calendar, a reminder found in Reminders); the card shows the evidence. Reads show what they found and are not stored in the ledger.
- **Never retried blindly.** After an uncertain outcome (the app stopped mid-write) nothing is run again. On the next start the action is reconciled by looking for a marker the app wrote into the created item. Found: `completed` with evidence. Not found: `failed`, safe to ask again. Not checkable (access removed): left waiting for a manual check.
- **Approved but never started** when the app stopped is cancelled, not run hours later after things changed.

## What is recorded where

| Record | Where | Kept |
| --- | --- | --- |
| Action records, approvals, evidence, failures | Activity Center ledger, account-owned | Until the account is deleted; cleared with the account |
| Commitments and callbacks | Commitment store, account-owned | Same |
| Conversations | Conversation store, account-owned | By the retention setting |
| Reads' results | Shown on the card only | Not stored |

## Not verified

The engine is unit-tested with in-memory calendar, reminder and contact services, which exist only in simulator builds. It has not been run against the real Calendar, Reminders or Contacts on a physical iPhone, so EventKit behaviour (recurring events, subscribed or read-only calendars, accounts that refuse writes, how the marker survives a sync) is **unverified**. Decisions here are rules this project chose; they are not a claim about what any regulation requires.
