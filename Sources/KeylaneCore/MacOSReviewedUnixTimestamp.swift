import Foundation

enum MacOSReviewedUnixTimestamp {
    static let slug = "unix-timestamp"
    static let revision = "e38232e713cc42a58cac81b8d3af9261fd1624e5"
    static let sdk = "1.104.25"
    static let current = "current-timestamp"
    static let decode = "timestamp-to-date"
    static let encode = "date-to-timestamp"
    static let currentCommandID = commandID(current)

    static let entries: [MacOSReviewedRaycastCommand.Entry] = [
        .init(slug: slug, revision: revision, apiVersion: sdk, commandID: currentCommandID,
              argument: nil, capabilities: ["clipboard.write", "feedback.toast", "preferences.read"]),
        .init(mode: .view, slug: slug, revision: revision, apiVersion: sdk, commandID: commandID(decode),
              argument: nil, capabilities: ["view.render", "preferences.read"]),
        .init(mode: .view, slug: slug, revision: revision, apiVersion: sdk, commandID: commandID(encode),
              argument: nil, capabilities: ["view.render", "preferences.read", "clipboard.write"]),
    ]

    static func commandID(_ name: String) -> String { "extension:raycast:destiner/unix-timestamp/" + name }

    static func permitsPreference(_ field: RaycastStorePreferenceSchema.Entry, commandID: String) -> Bool {
        guard commandID == self.commandID(decode) || commandID == self.commandID(encode),
              field.id.scope == .extensionWide, field.field.required != true else { return false }
        switch (field.id.name, field.field.type) {
        case ("format", "dropdown"), ("isUTC", "checkbox"): return true
        default: return false
        }
    }

    /// The upstream copy calls don't await the clipboard before reporting
    /// success. Change only the exact reviewed call sites in their build inputs.
    static func buildFiles(_ files: [MacOSExtensionBuild.File], entries: [String],
                           source: RaycastStoreSource) throws -> [MacOSExtensionBuild.File] {
        guard source.slug == slug, source.revision == revision else { return files }
        let edits = [
            "src/" + current + ".tsx": "await Clipboard.copy(timestamp.toString());",
            "src/" + encode + ".tsx": """
            try {
                  await Clipboard.copy(timestamp.toString());
                } catch {
                  await showToast({ style: Toast.Style.Failure, title: 'Could Not Copy Timestamp' });
                  return;
                }
            """
        ].filter { entries.contains($0.key) }
        let snapshot = try snapshot(for: source)
        guard Set(edits.keys).isSubset(of: Set(files.map(\.path))) else { throw RaycastStoreArtifactSeal.Failure.integrity }
        return try files.map { file in
            guard let replacement = edits[file.path] else { return file }
            let call = "Clipboard.copy(timestamp.toString());"
            guard snapshot.files.first(where: { $0.path == file.path })?.verifies(file.body) == true,
                  let text = String(data: file.body, encoding: .utf8),
                  text.components(separatedBy: call).count == 2 else { throw RaycastStoreArtifactSeal.Failure.integrity }
            return .init(path: file.path, body: Data(text.replacingOccurrences(of: call, with: replacement).utf8))
        }
    }

    static func snapshot(for source: RaycastStoreSource) throws -> RaycastStoreSnapshot {
        let treeSHA = "428d2d09db30ab12e546463ba1302bb9adb3b18d"
        let data = """
        {"sha":"\(treeSHA)","truncated":false,"tree":[
        {"path":".gitignore","mode":"100644","type":"blob","sha":"84fc7188f5137d9f72743561e242133d2ae0d431","size":252},
        {"path":".prettierrc.json","mode":"100644","type":"blob","sha":"6e778b4fb9c55ef12c8323a1ec7c92e81ef0a90e","size":52},
        {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"3b425853322879931d1435089dc5768092003a81","size":370},
        {"path":"assets","mode":"040000","type":"tree","sha":"9cac9747152b7f7d84436decb8c95ea5fe292fee"},
        {"path":"assets/command-icon.png","mode":"100644","type":"blob","sha":"e54c9fb272c355b742eae13beae0961e11eac223","size":236750},
        {"path":"eslint.config.js","mode":"100644","type":"blob","sha":"543274e97eca65e51e691710591f6f5244117287","size":160},
        {"path":"metadata","mode":"040000","type":"tree","sha":"24ce96752484f33f535eb1c5c63eeff75326a657"},
        {"path":"metadata/1.png","mode":"100644","type":"blob","sha":"3a80adf05356995e947a8f278b4fb31fbfc2b8d3","size":699084},
        {"path":"metadata/2.png","mode":"100644","type":"blob","sha":"9de73f8aed36c92c2bb8fee3c0cb5bedc00b603a","size":754178},
        {"path":"package-lock.json","mode":"100644","type":"blob","sha":"082b7b559edb18d9e0b02b21d60419c5daf977dc","size":88474},
        {"path":"package.json","mode":"100644","type":"blob","sha":"a50a1d1ca9c38478d78581fb29ddaff375c983a8","size":2189},
        {"path":"src","mode":"040000","type":"tree","sha":"d5ad7e2e3bd22c1ac4fbedcd91264c007c8efcc3"},
        {"path":"src/current-timestamp.tsx","mode":"100644","type":"blob","sha":"5d7994b71663b8e3cf4d04ccc22cae43699bc889","size":279},
        {"path":"src/date-to-timestamp.tsx","mode":"100644","type":"blob","sha":"9980ea9caf8cce296003fbdb03bd42907b855d6d","size":2954},
        {"path":"src/timestamp-to-date.tsx","mode":"100644","type":"blob","sha":"a61d56b7b4229c0218270ac2244f720bc04e5618","size":1631},
        {"path":"src/utils.ts","mode":"100644","type":"blob","sha":"a63827a43374f31f0ef6c596b399d268f3f6fa3b","size":5199},
        {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"072782e2e5c857f6f8e58f69d3b4738a664e6781","size":433}
        ]}
        """
        return try RaycastStoreSnapshot(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(data.utf8))
    }
}
