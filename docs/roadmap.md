# Roadmap and status

Where the product stands against the development briefs, and what is blocked. Updated with every version; see [CHANGELOG.md](CHANGELOG.md).

## Corrections to earlier assumptions

- **No permission engine, Activity Center or secretary-preference enforcement exists.** A briefing described them as existing. The code only stores the preferences. They must be built before any tool or connector can act.
- **There is no Echo connector in this app and there never was.** Echo Employment Agency is an internal company platform. This app does not depend on it, mention it, or require Tailscale. Support goes to a customer-facing endpoint or mailbox ([phase 8](#phases)).
- The Locally AI Shortcuts hand-off is gone; nothing external is needed to run the assistant.

## Phases

Order from the latest briefing. "Working" means built and exercised; "Written, untested on target" means code and unit tests exist but the real thing has not run.

| # | Phase | Status |
| --- | --- | --- |
| 1 | Native MLX inference engine | Written, untested on target. Streaming, stop, context, reuse, retrieval, validated tool requests. **Blocked:** the Metal Toolchain cannot be installed on the development Mac (its network is flagged metered), so MLX has never been compiled here |
| 2 | Automatic model installation and onboarding | Working in unit tests and the simulator: confirmation, device check, Wi-Fi gate, resumable verified download, repair. The real download has not run |
| 3 | Offline conversation and interruption testing | Interruption covered by tests with a fake engine. Offline and real-model interruption need a physical iPhone |
| 4 | Apple Contacts, Calendar, Reminders, Files | Contacts, Calendar, Reminders connect and feed the briefing (read only). Creating events and reminders and the Files picker are not built; they need the permission engine |
| 5 | Personal memory and commitments | Memory exists (owner-entered, editable, deletable, retrieved per message). Sources, confirmed versus inferred, search, commitment tracker: not built |
| 6 | Google and Microsoft connectors | Not started. Needs OAuth client IDs (Google Cloud and Microsoft Entra registrations), redirect URIs and, for Gmail, Google's restricted-scope verification |
| 7 | Daily briefing and Activity Center | Briefing shows appointments and reminders only. Activity Center, approvals, reversal: not built |
| 8 | Customer support submission | Not started. Needs an endpoint or mailbox access at `support@aiforpurepublicuse.ai` |
| 9 | Telephone screening | Not started. Needs a telephony provider account and legal review; see below |
| 10 | End-to-end physical iPhone testing | Not started. A paired iPhone 17 is available, but the build is blocked by phase 1 |

Real-time voice (continuous speech recognition and streaming speech with barge-in and echo cancellation) depends on phases 1 to 3 and is not started.

## Authentication and customer accounts

The authentication briefing (Apple, Google, Microsoft and email sign-in; automatic profile; one account linking several providers; profile in Settings) and the requirement to hold users on a secured cloud server are **not started**. Today accounts are local: a password hash in the Keychain, no server, no recovery.

Moving accounts to a cloud server is a change of architecture, so two decisions are needed first:

1. **Who runs the account store.** A managed identity service (for example Firebase Authentication, Auth0, Supabase Auth, AWS Cognito or Microsoft Entra External ID) gives Apple, Google, Microsoft and email sign-in, account linking, token verification, multi-factor and compliance certifications without operating password storage. Building it ourselves means owning all of that. A managed service is the smaller risk; it also means a third-party processor to disclose.
2. **What goes to the server.** Identity and basic profile only (name, email, linked providers) keeps memory, conversations and connector tokens on the phone, matching the local-first design. Encrypted sync of memory and preferences would allow device changes and recovery but sends personal knowledge off the device, with the key held by the customer. Full server-side storage contradicts the on-device intelligence promise.

Whatever is chosen, these rules from the briefing apply: Sign in with Apple, Google Sign-In and MSAL or standard OAuth 2.0 with PKCE; provider secrets never in the app; never merge accounts because the emails match, only after proving ownership of both; handle Apple's private relay address and missing profile fields on later sign-ins; keep the downloaded model separate from customer data (already done); no credentials or profile data to the support platform.

Developer accounts and configuration the sign-in work needs (none exist yet):

| Provider | Needed |
| --- | --- |
| Apple | Paid Apple Developer Program membership, the Sign in with Apple capability and entitlement on the App ID, a real bundle identifier (the current one is a placeholder) |
| Google | Google Cloud project, OAuth consent screen, an iOS OAuth client ID bound to the bundle identifier, the reversed client ID registered as a URL scheme, verification for sensitive and restricted scopes before public release |
| Microsoft | Microsoft Entra app registration (multi-tenant and personal accounts), redirect URI `msauth.<bundle id>://auth`, the Keychain access group for MSAL, API permissions per capability, publisher verification for broad consent |
| Backend | The chosen identity service's project, its API keys (public identifiers only in the app) and a place to run server-side token checks |

Sign-in must not be simulated when a provider is not configured: the button should say it is unavailable and why.

## Telephone screening

iOS does not let a third-party app answer or screen cellular calls. The workable design is carrier forwarding to a number that a telephony provider answers, with the secretary service running off the phone (always-on, authenticated, independent of any internal platform). Twilio ConversationRelay is the leading candidate. Conditional forwarding codes vary by carrier and can loop, so a dedicated test number comes first. Recording-consent and AI-disclosure rules differ by state and country. **No number will be bought, no forwarding turned on and no live communication enabled without explicit approval.**

## Decisions and inputs needed from the owner

1. Network for installing the Metal Toolchain (unblocks every real-model step).
2. Identity provider and what data goes to the cloud (above).
3. Apple Developer Program membership and a final bundle identifier.
4. Google Cloud and Microsoft Entra registrations when the connector phase starts.
5. Counsel review of the Gemma terms, recording consent and AI disclosure before release.
