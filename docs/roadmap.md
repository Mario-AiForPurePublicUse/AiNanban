# Roadmap and status

Where the product stands against the development briefs, and what is blocked. Updated with every version; see [CHANGELOG.md](../CHANGELOG.md).

## Corrections to earlier assumptions

- **The permission engine, Activity Center and enforcement of the authority modes were built in 0.5.0.** An earlier briefing described them as existing when they did not. They are unit-tested against in-memory services only; nothing has run against the real Calendar, Reminders or Contacts on a device ([permissions.md](permissions.md)).
- **There is no Echo connector in this app and there never was.** Echo Employment Agency is an internal company platform. This app does not depend on it, mention it, or require Tailscale. Support goes to a customer-facing endpoint or mailbox ([phase 8](#phases)).
- The Locally AI Shortcuts hand-off is gone; nothing external is needed to run the assistant.
- **The Metal Toolchain no longer blocks the build.** It is installed on the development Mac (build 27B47) and the whole project, including the real MLX engine, builds for iOS (2026-11-29). Earlier versions of this page and the audit said MLX had never been compiled; that is no longer true. Inference has still never run on a device.

## Settings

Every Settings screen does real work as of 0.3.0: My profile, Security (including change password and the re-lock delay), Privacy and data (export, clear, delete), Notifications (daily briefing reminder), Help and support (mail hand-off with a reference number), Legal and licences, Local Intelligence, Connectors (Apple live; Google, Microsoft and Files listed as unavailable with reasons) and Secretary preferences. Two things are stored but not applied because the assistant cannot act yet: the Restricted, Balanced and Proactive authority modes and the secretary preferences. Help and support has no server behind it, so there is no automatic confirmation email.

## Phases

Order from the latest briefing. "Working" means built and exercised; "Written, untested on target" means code and unit tests exist but the real thing has not run.

| # | Phase | Status |
| --- | --- | --- |
| 1 | Native MLX inference engine | Written, compiles for iOS, **never run on a device**. Streaming, stop, context, reuse, retrieval, validated tool requests. Next: run the first-run checklist on a physical iPhone ([local-intelligence.md](local-intelligence.md)) |
| 2 | Automatic model installation and onboarding | Working in unit tests and the simulator: confirmation, device check, Wi-Fi gate, resumable verified download, repair. The real download has not run |
| 3 | Offline conversation and interruption testing | Interruption covered by tests with a fake engine. Offline and real-model interruption need a physical iPhone |
| 4 | Apple Contacts, Calendar, Reminders, Files | Connect and feed the briefing; since 0.5.0 the assistant can search contacts, read the calendar and reminders, find free time and add events and reminders through the permission engine (unit-tested with in-memory services; not tried on a device). The Files picker is not built |
| 5 | Personal memory and commitments | Memory (owner-entered, editable, deletable, retrieved per message) now records where a note came from and whether it was confirmed or guessed. A commitment and callback tracker exists in the Schedule tab. Memory search is not built |
| 6 | Google and Microsoft connectors | Not started. Needs OAuth client IDs (Google Cloud and Microsoft Entra registrations), redirect URIs and, for Gmail, Google's restricted-scope verification |
| 7 | Daily briefing and Activity Center | Briefing shows appointments and reminders. The Activity Center (every action, approval, evidence and failure) and approval cards exist; reversing an action is not built |
| 8 | Customer support submission | Partly built (0.3.0): four request types prepare an email to `support@aiforpurepublicuse.ai` with a reference number. No server, attachments or automatic acknowledgement |
| 9 | Telephone screening | Milestone A done (0.4.0). In 0.5.0 a FastAPI gateway was built and tested locally against a simulated provider. Nothing live. See [Telephone screening](#telephone-screening) |
| 10 | End-to-end physical iPhone testing | Not started. A paired iPhone 17 is available and the build is no longer blocked; running it needs the owner's signing team ([how](development-environments.md#running-on-a-physical-iphone)). The model qualification run, the voice checklist and the real-calendar checks wait for it |

Voice conversation exists since 0.5.0 (on-device recognition, streaming speech, mute, interrupt, end) and is unit-tested with fakes; it has not run on a device. **Barge-in by voice and echo cancellation are not built**: the microphone is closed while the assistant speaks ([voice.md](voice.md)).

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

iOS does not let a third-party app answer or screen cellular calls. The design is carrier forwarding to a number a telephony provider answers, with the secretary service running off the phone: always on, authenticated and independent of any internal platform. The architecture is in [architecture.md](architecture.md), the decisions in [adr/](adr/README.md), the operating detail in [telephony.md](telephony.md) and the contract in [api/](api/README.md).

| Milestone | Scope | Needs approval or external setup | Status |
| --- | --- | --- | --- |
| **A** Foundation | Architecture, decisions, call state machine, API contract, permission boundaries, simulated telephone infrastructure; release management and the in-app version history | No | **Done in 0.4.0** (simulated only) |
| **B** Real telephone conversation | A dedicated test number; real incoming calls, natural conversation, interruption and message-taking with synthetic data | Yes: provider account, number, hosting, hosted model, spending cap ([phase-b-requirements.md](phase-b-requirements.md)) | The gateway is built and tested locally against a simulated provider (0.5.0). No provider, number, hosting, hosted model or real call |
| **C** Physical iPhone handover | Authenticated VoIP registration; verified call transfer to a physical iPhone | Yes: Apple Developer membership, VoIP push credential | Not started |
| **D** Carrier forwarding | Conditional and unconditional forwarding on an approved test line; voicemail and loop prevention | Yes: a test line and carrier access | Not started |
| **E** Authorized secretary actions | Permission engine, approved knowledge, calendar availability, pending scheduling requests, verified actions | Calendar access | The app's engine, availability planner and verified actions are built (0.5.0, unit-tested); the telephone side (profile, pending requests) is built in the gateway and simulated. Nothing runs against a real calendar for a caller |
| **F** Product integration | Calls tab, Activity Center, notifications, personal voice, setup experience | No | Activity Center and Schedule built (0.5.0); the Calls tab is still a placeholder |
| **G** Commercial hardening | Remaining audit findings, security testing, privacy review, cost measurement, accessibility, reliability | Counsel, testers | Not started |

**No number will be bought, no forwarding turned on, no paid service subscribed, no live call made and no private customer information uploaded without explicit approval.** A milestone that needs external configuration, spending, customer data or carrier changes does not start by itself.

## Decisions and inputs needed from the owner

1. Identity provider and what data goes to the cloud (above).
2. Apple Developer Program membership and a final bundle identifier.
3. A physical-iPhone run of the on-device model: open the project in Xcode with your signing team, per [local-intelligence.md](local-intelligence.md#first-run-on-a-physical-iphone).
4. For milestone B: the nine decisions in [phase-b-requirements.md](phase-b-requirements.md#decisions-only-the-owner-can-make), starting with the provider evaluation (the gateway framework is accepted for the local gateway, [ADR 0001](adr/0001-gateway-framework.md)).
5. Google Cloud and Microsoft Entra registrations when the connector phase starts.
6. Counsel review of the Gemma terms, recording consent, AI disclosure and the privacy policy before release.
