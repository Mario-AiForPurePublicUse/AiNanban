# Messaging

The conversation screen, how it uses the system's glass material, what it keeps, and what was and was not verified. Code: `AiNanBan/ChatView.swift`, `AiNanBan/Messaging/`, `AiNanBan/Model/ChatStore.swift`. Related: [permissions](permissions.md) · [voice](voice.md) · [persistence](persistence.md) · [security](security.md).

## Design rules

- **Glass for controls, never for what is being read.** The message box and the scroll-to-latest button float on glass; message bubbles are solid, so text keeps its contrast whatever is behind it. The palette, the orb and the navigation are unchanged.
- **Native Liquid Glass where the system has it.** On iOS 26 and later the floating controls use `glassEffect` inside a `GlassEffectContainer` so neighbouring glass blends. On iOS 18 to 25 they use `.regularMaterial` with a hairline border. With **Reduce Transparency** on they are solid and bordered. The minimum supported iOS stays 18. The choice is a small pure function (`FloatingSurfaceStyle.resolve`) with its own test.
- **The scroll follows a reply only while the reader is at the end of it.** If the owner scrolls up to read something, new words do not pull them back; a scroll-to-latest button appears instead. Sending a message always scrolls to it.
- **Streaming is batched.** Words are shown at most every 60 ms (`ChatStore.flushInterval`), not once per token. VoiceOver is told "the assistant is writing a reply" rather than announcing every update, and reads the whole reply once.
- **Nothing is pretended.** Replies from the Simulator's demonstration engine are labelled as demonstration in the banner, on each reply and on each action card. The suggestion chips appear only when the model can answer.

| In the Simulator, with sample data | |
| --- | --- |
| ![An action waiting for approval](images/0.5.0-chat-approval-card.png) | ![The same action after approval, with what was checked](images/0.5.0-chat-action-done.png) |
| An event proposed in Restricted mode: exactly what will happen, why approval is needed, the calendar, when the approval expires, and Approve, Decline and Change | After Approve: the action was rechecked, run and read back. "Found on your calendar" is the evidence; the label says nothing real was changed |
| ![Free times found](images/0.5.0-chat-availability-card.png) | ![Dark appearance](images/0.5.0-chat-dark.png) |
| A read runs without asking and lists the free slots it found | Dark appearance; the composer glass keeps its contrast |
| ![Largest text size](images/0.5.0-chat-largest-text.png) | ![Activity Center](images/0.5.0-activity-center.png) |
| The largest accessibility text size after the fix described below | The Activity Center keeps every action and its evidence |

There is no "before" picture: the chat in 0.4.0 cannot be run in the Simulator at all (it was the stub error, then a crash). The earlier design was a flat list of bubbles with a text field pinned to the bottom, no history and no action cards.

## What the screen does

- **History.** Every exchange is saved as it happens; closing and reopening the app returns to the last conversation (checked in the Simulator: the history and each card's state and evidence survived a relaunch). The menu starts a new conversation or opens the list, where one can open or delete any conversation or all of them.
- **Per message.** Copy (long-press), Read aloud, and, on the last answer, Regenerate. A failed answer shows the real reason and Try again, which does not repeat the owner's message.
- **Stop.** The send button becomes Stop while an answer is written. What was written stays, is marked "Stopped", and **proposes nothing**: an unfinished answer never starts an action.
- **Regenerate.** The new answer replaces the old one. If it proposes an identical action, the existing action is shown instead of a second one (tested).
- **Unsent text** survives closing the conversation and starting a new one.
- **Voice.** When the draft is empty the send button is a waveform that starts a voice conversation; see [voice](voice.md).

## Action cards

A message that led to an action shows a card under it, bound to the exact `ActionRecord`: the plain-language description, whether it ran on sample data, the state (Waiting for your approval, Done, Failed, Declined…), the reason for the permission decision, the account's calendar and the expiry, and the verified result. Cards exist for every tool in [permissions](permissions.md#tools): contact matches (to choose from), available times (tapping one prepares a request), calendar and reminder lists, pending, completed and failed actions, commitments and callbacks. A card shows a result only if the service really returned it; it never invents one.

## Accessibility

Checked in the Simulator only; **not audited with VoiceOver on a device**.

- Every control has a label and the send, mic, stop and scroll buttons are 44 pt. The status under the name is spoken with it ("AiNanBan, Demonstration mode").
- Dynamic Type: at the largest accessibility size the first version of the demonstration banner took half the screen and the send arrow overflowed its circle. The banner is now short and capped at the largest standard size, the glyphs in the 44 pt buttons are fixed-size, and the placeholder shortens to "Message". Checked at that size and in dark mode.
- Reduce Motion stops the orb's motion (existing behaviour, reused). Reduce Transparency and Increased Contrast switch glass to solid surfaces by the rule above; the Simulator's preference could not be toggled from the command line, so that path is covered by the unit test of the rule, not by a screenshot.
- The Return key in the message box inserts a new line, and it is labelled "return", not "send" (it was labelled "send" while adding a line, which was wrong).

## Not verified

Liquid Glass was seen only in the iOS 27.2 Simulator. The iOS 18 to 25 material path was not run on any older system. Performance with very long conversations is tested for storage (1000 messages, 50 saves under two seconds on the main thread), not for scroll smoothness on a device.
