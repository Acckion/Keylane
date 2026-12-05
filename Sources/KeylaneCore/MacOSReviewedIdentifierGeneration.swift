import Foundation

/// Limits for the reviewed generators, not changes to the runner's global quotas.
enum MacOSReviewedIdentifierGeneration {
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
        let key = hex("uuidHistory")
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
