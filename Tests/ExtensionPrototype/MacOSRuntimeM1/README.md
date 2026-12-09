# macOS runtime M1 acceptance

The production helper is in Sources/KeylaneExtensionBuildHelper. This directory
contains only the signed first-party product-composition host and documentation;
it is never included in Keylane.app. The native host exercises the actual Core
profile, OS signature checks, Keychain, compiler, seal, registry and installer.

See [implementation and acceptance](../../../docs/MACOS-BUILD-M1.md).
The compile subset probe remains 3/incomplete. The product composition and the
aggregate check pass only when all required observations and cleanup succeed.
All executable candidates use an existing Apple Development identity. No ad-hoc
fallback, public extension execution or product runtime activation is permitted.

### Batch 18 fixed Store candidates

Batch18Offline.swift uses the testable KeylaneCore module, the built extension
build and run helpers, and the compiler matching the digest in
Resources/ExtensionBuildToolchain.json. Pass the slug, a local fixture root,
the temporary helper directory (including esbuild), and a clean output directory.
The fixture root contains each complete extension subtree at the revision in
MacOSReviewedBatch18, with React 19.0.0, react-reconciler 0.31.0 and scheduler
0.25.0 archives under archives/NAME.tgz. Production source and archive verifiers
check all inputs. The fixture uses an in-memory P-256 key and a disposable registry.

Run batch18_offline.py with the absolute run helper path, slug and output
directory from that fixture. It uses the actual bundles reopened from the
receipt, with simulated host acknowledgments and no system pasteboard writes.
Verify Dice and Coin before Random Date Generator.

### Batch 19 fixed Store candidates

Use the same Batch18Offline.swift receipt entry with base64 and slugify. Add
the complete pinned subtrees and locked js-base64 3.7.8 and slugify 1.6.6
archives under archives/NAME.tgz. Run batch19_offline.py with the run helper
path, output directory, and slug to verify the exact bundles against simulated
clipboard replies.
