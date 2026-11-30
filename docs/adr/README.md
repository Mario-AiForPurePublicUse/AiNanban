# Architecture decision records

Short records of decisions that are hard to reverse or that the rest of the design depends on. Each states its status, why, what it costs, and what was not verified.

| # | Decision | Status |
| --- | --- | --- |
| [0001](0001-gateway-framework.md) | Telephone gateway in Python with FastAPI | Accepted for the local gateway (built in 0.5.0); deployment still needs the owner |
| [0002](0002-telephone-provider.md) | Twilio Programmable Voice and ConversationRelay behind a provider interface | Proposed, evaluation only |
| [0003](0003-two-intelligence-environments.md) | Separate personal and telephone intelligence, no silent fallback between them | Accepted |
| [0004](0004-call-state-machine-as-data.md) | The call state machine is defined once as data | Accepted |
| [0005](0005-telephone-secretary-profile.md) | A minimal, revocable Telephone Secretary Profile | Accepted; gateway side implemented and simulated in 0.5.0, the app side is not built |
| [0006](0006-release-management.md) | One release source, generated everywhere else | Accepted, implemented |
| [0007](0007-voip-handover.md) | Hand a call to the owner through the provider's client leg | Proposed, unverified against real calls |
| [0008](0008-authentication-providers.md) | Authentication providers: preparation without connecting any | Proposed, evaluation only |
| [0009](0009-inference-runtime-selection.md) | Choose the inference engine before any model call; compile the stand-in out of device builds | Accepted, implemented |

Statuses: **Accepted** is in force. **Proposed** is a recommendation that waits for the owner, or for a fact only a real test can confirm. A decision is changed by adding a new record that supersedes it.
