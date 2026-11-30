# 0003. Separate personal and telephone intelligence, no silent fallback between them

**Status:** Accepted.

## Decision

Two independent environments:

- **Personal Intelligence** runs on the iPhone with the on-device model. It handles private conversation, personal knowledge and authorized local actions, and sees the owner's full memory.
- **Telephone Intelligence** is hosted and handles calls when the phone is unavailable. It sees only the Telephone Secretary Profile and what the caller says.

Neither is a fallback for the other. If the on-device model is not ready the app says why. If hosted inference is unavailable the provider-level fallback route takes the call (voicemail, a verified fallback destination or a message service) and the caller is never sent to an unauthorized cloud model.

## Reasons

- The owner's complete memory must never be needed off the phone; a hosted model that could read it would contradict the on-device promise.
- A silent fallback to cloud inference would send private content somewhere the owner did not agree to. The brief forbids it.
- Model selection stays independent of the telephone and speech providers, so each can change alone.

## Consequences

- Two prompts, two evaluation sets and two sets of limits to maintain.
- The app must disclose, before telephone processing is enabled, that call content is processed off the device. It must not claim that all data stays on the device once that is on.
- Real customer information is not sent to a hosted model during development; synthetic data is used.
