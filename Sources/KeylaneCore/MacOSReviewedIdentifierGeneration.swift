import Foundation

/// Limits for the reviewed generators, not changes to the runner's global quotas.
package enum MacOSReviewedIdentifierGeneration {
    static let maximumCount = 50
    static let maximumClipboardBytes = 4_096

    enum Output {
        case uuid, base32, typeID(prefix: String)

        var identifierBytes: Int {
            switch self {
            case .uuid: return 36
            case .base32: return 26
            case .typeID(let prefix): return prefix.isEmpty ? 26 : prefix.utf8.count + 27
            }
        }
    }

    enum Command: String, CaseIterable {
        case generate, generateV5, generateV7, generateUlid, generateTypeID

        var arguments: MacOSReviewedCommandArguments {
            switch self {
            case .generate, .generateV7: return .init(names: ["numberOfUUIDsToGenerate"], requiredCount: 0)
            case .generateV5: return .init(names: ["name", "numberOfUUIDsToGenerate"], requiredCount: 1)
            case .generateUlid: return .init(names: ["numberOfULIDsToGenerate"], requiredCount: 0)
            case .generateTypeID: return .init(names: ["prefix", "numberOfUUIDsToGenerate"], requiredCount: 1)
            }
        }

        /// Explicit defaults also cover TypeID's assignment to an omitted
        /// count, without making the guest's launch arguments mutable.
        func normalized(_ values: [String: String], v7Base32: Bool = false) -> [String: String]? {
            guard arguments.ordered(values) != nil, let countKey = arguments.names.last else { return nil }
            let output: Output
            switch self {
            case .generate, .generateV5: output = .uuid
            case .generateV7: output = v7Base32 ? .base32 : .uuid
            case .generateUlid: output = .base32
            case .generateTypeID:
                guard let prefix = values["prefix"] else { return nil }
                output = .typeID(prefix: prefix)
            }
            guard let quantity = MacOSReviewedIdentifierGeneration.count(values[countKey], output: output) else { return nil }
            var normalized = values
            normalized[countKey] = String(quantity)
            return normalized
        }
    }

    static let revision = "886cbd73fe377ad1d8f0c17083e6cd4c96748a33"
    static let slug = "uuid-generator"
    static let historyKey = "uuidHistory"

    static func command(_ id: String) -> Command? {
        let prefix = "extension:raycast:jmaeso/uuid-generator/"
        guard id.hasPrefix(prefix) else { return nil }
        return Command(rawValue: String(id.dropFirst(prefix.count)))
    }

    package static func upgradeAdditions(_ installation: RaycastStoreInstallation) -> [String] {
        guard installation.source.slug == slug, installation.source.revision == revision else { return [] }
        let installed = Set(installation.manifest.commands.map(\.id))
        return MacOSReviewedRaycastCommand.entries.filter {
            $0.slug == slug && $0.revision == revision && !installed.contains($0.commandID)
        }.map(\.commandID)
    }

    static func isExpectedUpgrade(_ current: RaycastStoreInstallation, replacement: RaycastExtensionManifest) -> Bool {
        let additions = upgradeAdditions(current)
        guard !additions.isEmpty else { return false }
        return Set(replacement.commands.map(\.id)) == Set(current.manifest.commands.map(\.id)).union(additions)
    }

    static func buildFiles(_ files: [MacOSExtensionBuild.File], entries: [String],
                           source: RaycastStoreSource) throws -> [MacOSExtensionBuild.File] {
        guard source.slug == slug, source.revision == revision else { return files }
        let history = MacOSReviewedIdentifierHistory.path
        let projected: [MacOSExtensionBuild.File]
        if entries.contains(history) {
            guard files.contains(where: { $0.path == history }) else { throw RaycastStoreArtifactSeal.Failure.integrity }
            projected = files.map { $0.path == history ? .init(path: history, body: MacOSReviewedIdentifierHistory.source) : $0 }
        } else { projected = files }
        let replacements = Dictionary(uniqueKeysWithValues: Command.allCases.map {
            ("src/" + $0.rawValue + ($0 == .generateTypeID ? ".ts" : ".tsx"), $0)
        })
        guard entries.contains(where: { replacements[$0] != nil }) else { return projected }
        let entropyPath = "node_modules/@keylane/id-entropy/"
        guard !files.contains(where: { $0.path.lowercased().hasPrefix(entropyPath) }) else {
            throw RaycastStoreArtifactSeal.Failure.integrity
        }
        let patched = Set(["node_modules/uuid", "node_modules/typeid-js/node_modules/uuid"].flatMap { root in
            ["rng.js", "native.js"].map { root + "/dist/esm-browser/" + $0 }
        })
        guard patched.isSubset(of: Set(files.map(\.path))) else { throw RaycastStoreArtifactSeal.Failure.integrity }
        return projected.map { file in
            if let command = replacements[file.path], entries.contains(file.path) {
                return .init(path: file.path, body: sourceForCommand(command))
            }
            if patched.contains(file.path) {
                return .init(path: file.path, body: Data("import { crypto } from '@keylane/id-entropy';\n".utf8) + file.body)
            }
            return file
        } + [
            .init(path: entropyPath + "package.json", body: Data(#"{"name":"@keylane/id-entropy","type":"module","main":"index.js"}"#.utf8)),
            .init(path: entropyPath + "index.js", body: Data("export const crypto = ".utf8) +
                Data(randomFactory.utf8) + Data("(globalThis.keylane.randomID);".utf8))
        ]
    }

    static func sourceForCommand(_ command: Command) -> Data {
        let imports: String
        let generator: String
        let kind: String
        switch command {
        case .generate:
            (imports, generator, kind) = ("import { v4 } from 'uuid';", "v4", "uuidV4")
        case .generateV5:
            (imports, generator, kind) = ("import { v5, validate } from 'uuid';",
                "(() => { if (!validate(prefs.uuidNamespace)) throw new Error('Invalid UUID namespace'); return () => v5(args.name, prefs.uuidNamespace); })()", "uuidV5")
        case .generateV7:
            (imports, generator, kind) = ("import { v7 } from 'uuid'; import { typeid } from 'typeid-js';",
                "(prefs.base32Encoding ? () => typeid('').toString() : v7)", "uuidV7")
        case .generateUlid:
            (imports, generator, kind) = ("import { detectPRNG, monotonicFactory } from 'ulidx'; import { crypto } from '@keylane/id-entropy';",
                "monotonicFactory(detectPRNG({ crypto }))", "ulid")
        case .generateTypeID:
            (imports, generator, kind) = ("import { typeid } from 'typeid-js';", "() => typeid(args.prefix).toString()", "typeid")
        }
        let countField = command.arguments.names.last!
        return Data("""
        import { Clipboard, LocalStorage, getPreferenceValues, showHUD } from '@raycast/api';
        \(imports)
        export default async ({ arguments: args }) => {
          const prefs = getPreferenceValues();
          const count = Number(args.\(countField));
          if (!Number.isInteger(count) || count < 1 || count > \(maximumCount) || prefs.defaultAction !== 'copy') {
            throw new Error('Invalid generation request');
          }
          const next = \(generator);
          const identifiers = Array.from({ length: count }, () => {
            const value = next();
            return prefs.upperCaseLetters ? value.toUpperCase() : value;
          });
          const copy = identifiers.join("\\r\\n");
          if (copy.length > \(maximumClipboardBytes)) throw new Error('Identifier output exceeds clipboard limit');
          const stored = await LocalStorage.getItem('\(historyKey)');
          const history = stored === undefined ? [] : JSON.parse(stored);
          if (!Array.isArray(history)) throw new Error('Invalid history');
          const timestamp = new Date().toISOString();
          for (const uuid of identifiers) history.push({ uuid, timestamp, type: '\(kind)' });
          // The runner discards all effects on rejection. A full history
          // must not queue copy/HUD, and the host persists before dispatch.
          await LocalStorage.setItem('\(historyKey)', JSON.stringify(history));
          await Clipboard.copy(copy);
          await showHUD('已复制 ' + identifiers.length + ' 个标识符');
        };
        """.utf8)
    }

    /// The upstream commands accept parseInt prefixes. Reject ambiguous or
    /// oversized values at the host instead of reporting partial success.
    static func count(_ supplied: String?, output: Output) -> Int? {
        let text = supplied ?? "1"
        guard (1...2).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }),
              let count = Int(text), (1...maximumCount).contains(count) else { return nil }
        if case .typeID(let prefix) = output {
            guard (1...63).contains(prefix.utf8.count),
                  prefix.utf8.allSatisfy({ (97...122).contains($0) || $0 == 95 }),
                  !prefix.hasPrefix("_"), !prefix.hasSuffix("_") else { return nil }
        }
        return count * (output.identifierBytes + 2) - 2 <= maximumClipboardBytes ? count : nil
    }

    /// Validate the entire projected installation snapshot, including unrelated
    /// keys and the runtime's UTF-16 hex encoding overhead. Nothing is written.
    static func historyFits(snapshot: Data, replacingWith json: String) -> Bool {
        guard json.utf8.count <= MacOSReviewedRaycastLocalStorage.maximumBytes,
              (try? MacOSReviewedRaycastLocalStorage.validate(snapshot)) != nil,
              var entries = try? JSONDecoder().decode([[String]].self, from: snapshot),
              (try? JSONSerialization.jsonObject(with: Data(json.utf8))) is [[String: Any]] else { return false }
        func hex(_ text: String) -> String {
            text.utf16.map { String(format: "%04x", $0) }.joined()
        }
        let key = hex(historyKey)
        let entry = [key, "s" + hex(json)]
        if let index = entries.firstIndex(where: { $0[0] == key }) { entries[index] = entry }
        else { entries.append(entry) }
        guard let encoded = try? JSONEncoder().encode(entries) else { return false }
        return (try? MacOSReviewedRaycastLocalStorage.validate(encoded)) != nil
    }

    /// Package-private Web Crypto subset for the reviewed build wrapper. Each
    /// group of four base64url characters represents three full native bytes.
    /// No host object, fallback PRNG, global changes, or Node module is exposed.
    static let randomFactory = #"""
    (randomID => {
      "use strict";
      let budget = 4096;
      const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
      const indexOf = Function.call.bind(String.prototype.indexOf);
      return Object.freeze({
        getRandomValues(bytes) {
          if (!(bytes instanceof Uint8Array) || bytes.length > 1024 || bytes.length > budget) {
            throw new RangeError("Invalid reviewed random request");
          }
          if (bytes.length === 0) return bytes;
          budget -= bytes.length;
          const length = Math.ceil(bytes.length / 3) * 4;
          const encoded = randomID(length);
          if (typeof encoded !== "string" || encoded.length !== length) throw new Error("Randomness unavailable");
          for (let i = 0, j = 0; i < encoded.length; i += 4) {
            const a = indexOf(alphabet, encoded[i]), b = indexOf(alphabet, encoded[i+1]);
            const c = indexOf(alphabet, encoded[i+2]), d = indexOf(alphabet, encoded[i+3]);
            if (a < 0 || b < 0 || c < 0 || d < 0) throw new Error("Invalid random response");
            if (j < bytes.length) bytes[j++] = (a << 2) | (b >> 4);
            if (j < bytes.length) bytes[j++] = (b << 4) | (c >> 2);
            if (j < bytes.length) bytes[j++] = (c << 6) | d;
          }
          return bytes;
        }
      });
    })
    """#
}
