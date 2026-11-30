# 0008. Authentication providers: preparation without connecting any

**Status:** Proposed, evaluation and preparation only. **No authentication provider is connected, no project or account was created at any provider, and no sign-in has been tried.** The owner decides the open questions in the audit (I2) before anything is built.

## Context

Accounts today exist only on the iPhone: an email and password stored as a salted hash in the Keychain. A cloud account is needed for the telephone gateway (it must know which customer a call belongs to), for a second device, and for recovery. The brief names Apple, Google, Microsoft and email as the sign-in methods, asks for Firebase to be evaluated, and forbids connecting a live provider without approval.

## What is prepared in this version

| Piece | State |
| --- | --- |
| Local data is keyed by an account, not by "whoever is signed in": `AccountKey` (the SHA-256 of the normalised email) stamps memory, conversations, actions and commitments, and data belonging to another key is set aside, never shown or deleted ([persistence](../persistence.md#account-isolation)). A cloud user id can replace the email as the input to the same key without changing any store | Built and tested |
| The gateway authenticates customer endpoints through a `TokenVerifier` interface. The customer id is only ever taken from the verified token's `sub`; a request field cannot name a customer. The one verifier built is an HS256 development verifier (audience, expiry and 24-hour lifetime checked, `none` and other algorithms refused). **The gateway refuses to start in production** with it, and refuses to start in production at all until an identity verifier exists | Built and tested (`telephony/gateway`) |
| Deletion order, linking rules and re-authentication requirements are written down below | Documented, not implemented |
| Sign in with Apple, Google, Microsoft, Firebase | **Not built, not connected** |

## Evaluation

**Firebase Authentication (Identity Platform)** covers email, Apple, Google and Microsoft sign-in, account linking, ID tokens and optional multi-factor, so the app and the gateway do not store or hash passwords. Its costs: Google becomes a processor of sign-in data and appears in the privacy policy and label; the user store is less portable than a standard OIDC provider; Microsoft sign-in sits in a pricing tier this evaluation could not confirm; and the Apple requirement below applies. Alternatives with the same coverage are Auth0, Supabase Auth, AWS Cognito and Microsoft Entra External ID. The audit ([sections 7 and 12](../audit.md)) has the full comparison. **Recommendation, unchanged: Firebase is the smallest integration for an iOS-only app, and a generic OIDC verifier in the gateway keeps the choice reversible.** Nothing here has been verified by using any of them.

## Rules any choice must follow

1. **Sign in with Apple.** Offering Google or Microsoft as a primary login triggers App Store Guideline 4.8: an equivalent privacy-preserving option must be offered, which Sign in with Apple satisfies. It needs a paid Developer Program membership and the capability on the App ID. Apple may supply a private-relay email, and the name and email only on the first sign-in, so both must be stored then.
2. **Linking.** Never merge accounts because the emails match. Sign in, then link another provider after re-authentication, and handle "credential already in use" and "account exists with a different credential" as explicit, explained cases.
3. **Deletion.** The in-app deletion that exists locally must also delete the cloud user and everything held for it, revoke the Apple token with its authorisation code, and require a recent sign-in first. Deleting a user in a provider's console does not revoke Apple's authorisation.
4. **Server side.** The gateway verifies the ID token's signature against the provider's published keys, its audience and its expiry on every customer request, and derives the customer from it. The app holds no provider secret.
5. **Protecting the project.** Enable App Check with App Attest, set API restrictions and quotas.
6. **Support independence.** The support flow must work without an account and must never receive credentials or profile data.
7. **Local-first.** Which data goes to the cloud is the owner's decision (I2): identity and basic profile only keeps memory and conversations on the phone and is the recommendation.

## Questions only the owner can answer

Which providers at launch; whether anyone may use the app without an account; whether new-phone restore (encrypted sync) is wanted; who owns the Apple Developer and provider accounts.

## Not verified

Any behaviour of any provider's SDK, pricing, quotas or review outcome. Pricing and policy statements come from the audit's reading of public pages on 2026-11-28 and may have changed.
