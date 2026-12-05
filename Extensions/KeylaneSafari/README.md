# Keylane Safari connector prototype

The popup asks for up to 60 seconds of access to the current HTTPS tab. The extension never requests all-sites access, registers a content script, or exposes a message endpoint to webpages. It reads at most 3 KiB of main-frame rendered plain text, and only after the native peer has accepted the approval. The offer contains a random ID and origin, not the URL path, title, tab identifier or page body.

The native peer must be the signed, embedded Safari Web Extension's native handler. A Keylane packaging integration must isolate Safari profiles, establish a connection with the containing app, and bind each approval once to a live, independently reviewed command visit. The message formats are:

- Browser offers `{kind: "approved", id, origin}`.
- Native acknowledges with `{kind: "ready", id}` only after attaching the approval to that visit.
- Native asks for a sample with `{kind: "sample", id, includeText, sequence}`. Sequence numbers start at 1. Only one request may be active.
- Browser replies with `{kind: "sampleResult", sequence, sample}` where `sample` is null or `{id, origin, text?}`. Match the reply to the connection and request before passing the sample to the Swift adapter. On disconnection, revoke the Swift connection and discard pending responses.

The current Keylane package does not embed this extension or connect it to the Launcher. Do not treat a native port's existence, a message from a webpage, or an OS URL handler as authorization. No shared file or pasteboard is used to exchange page text.

Run the synthetic browser tests with `node --test Tests/ExtensionPrototype/MacOSRuntimeM2/safari-grant.test.mjs`. These tests do not open Safari. The native packaging work and installed Safari testing are separate from the protocol fixture.
