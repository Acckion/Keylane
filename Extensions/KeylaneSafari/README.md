# Keylane Safari connector prototype

The popup asks for up to 60 seconds of access to the current HTTPS tab. The extension never requests all-sites access, registers a content script, or exposes a message endpoint to webpages. It reads at most 3 KiB of main-frame rendered plain text, and only after the native peer has accepted the approval. The offer contains a random ID and origin, not the URL path, title, tab identifier or page body.

The browser calls Safari's one-shot native message API. The native handler uses the Safari-provided profile UUID and forwards only bounded frames to the mutually authenticated XPC endpoint. The containing app must arm the relay for a live, independently reviewed command visit. The message formats are:

- Browser offers `{kind: "approved", id, origin}`. Native responds `{kind: "ready", id}` only if the visit is armed and the offer passes validation.
- Browser pulls work with `{kind: "poll", id}`. Native returns `idle` or `{kind: "sample", id, includeText, sequence}`. Sequence numbers start at 1. Only one request may be active.
- Browser replies with `{kind: "sampleResult", id, sequence, sample}` where `sample` is null or `{id, origin, text?}`. The relay matches the profile, visit, approval and exact sequence before delivering the response.
- `{kind: "revoked", id}` ends the matching visit. On visit end or timeout, Keylane rejects late samples and releases any pending read.

The default Keylane package does not include the connector. The opt-in development package (`KEYLANE_SAFARI_PREVIEW=1`) embeds the signed Safari extension and the on-demand LaunchAgent. The three signed components share the macOS team-prefixed App Group. Separate XPC services authenticate the exact Safari extension and containing app bundle identities, respectively. Registration via `SMAppService` and arming require a native prompt for a pinned reviewed Launcher command with the requested browser grant. Leaving the visit retires the local and helper leases. No shared file or pasteboard is used to exchange page text.

Run the synthetic browser tests with `node --test Tests/ExtensionPrototype/MacOSRuntimeM2/safari-grant.test.mjs` and the native in-memory tests with `swift test --filter MacOSReviewedSafariRelayTests`. A preview DMG can be built with `KEYLANE_SAFARI_PREVIEW=1 bash scripts/package.sh` and checked with `scripts/verify-package.py`. None of these checks registers the service, launches Safari or installs the app. No public extension has received the Safari browser grants. Live Safari consent, actual service registration and the signed XPC handshake are separate acceptance steps.
