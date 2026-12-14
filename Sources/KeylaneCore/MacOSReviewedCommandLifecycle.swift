import Foundation

package enum MacOSReviewedCommandLifecycle {
    package enum LaunchType: String, Codable, Sendable { case userInitiated, background }

    package struct Input: Codable, Equatable, Sendable {
        package var type: LaunchType = .userInitiated
        package var context: String?
        package var fallbackText: String?
        static let maxHops = 8
        var depth = 0
        // Command history belongs to the host. A wire round trip must never
        // produce a forwarded invocation that can continue the chain.
        fileprivate var ancestors: [String] = []
        private enum CodingKeys: String, CodingKey { case type, context, fallbackText, depth }

        package init(type: LaunchType = .userInitiated, context: String? = nil, fallbackText: String? = nil, forwarded: Bool = false) {
            self.type = type; self.context = context; self.fallbackText = fallbackText; self.depth = forwarded ? 1 : 0
        }

        // Seed only a fresh root list. Never replace the extension's own nonempty
        // controlled value, a user's edit, or a restored navigation entry.
        package func initialSearchText(depth: Int, controlled: String?, isNew: Bool) -> String? {
            guard isNew, depth == 0, controlled?.isEmpty != false, let fallbackText,
                  !fallbackText.isEmpty, fallbackText.utf8.count <= 256 else { return nil }
            return fallbackText
        }

        package var forwarded: Bool { depth > 0 }

        package var valid: Bool {
            (0...Self.maxHops).contains(depth) && (context.map(Self.validContext) ?? true) && (fallbackText?.utf8.count ?? 0) <= 512
        }

        static func validContext(_ raw: String) -> Bool {
            guard raw.utf8.count <= 2048, let dictionary = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            else { return false }
            func safe(_ value: Any, depth: Int) -> Bool {
                guard depth <= 5 else { return false }
                if let fields = value as? [String: Any] {
                    return fields.count <= 32 && fields.allSatisfy { key, value in
                        !key.isEmpty && key.utf8.count <= 96 && !["__proto__", "prototype", "constructor"].contains(key) && safe(value, depth: depth + 1)
                    }
                }
                if let items = value as? [Any] { return items.count <= 32 && items.allSatisfy { safe($0, depth: depth + 1) } }
                return value is String || value is NSNumber || value is NSNull
            }
            return safe(dictionary, depth: 0)
        }
    }

    package struct Launch: Decodable, Sendable {
        package let command: String
        package let extensionName: String?
        package let ownerOrAuthorName: String?
        package let type: LaunchType
        package let context: String?
        package let arguments: [String: String]?
        package let fallbackText: String?
        // Only guest launch effects accept scalar values. URL arguments keep their string-only contract.
        private struct Argument: Decodable {
            let text: String
            init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer()
                if let string = try? value.decode(String.self) {
                    text = string
                } else if let flag = try? value.decode(Bool.self) {
                    text = String(flag)
                } else {
                    let number = try value.decode(Double.self)
                    guard number.isFinite else {
                        throw DecodingError.dataCorruptedError(in: value, debugDescription: "Invalid launch argument")
                    }
                    if abs(number) < 1e15, let integer = Int(exactly: number) {
                        text = String(integer)
                    } else {
                        text = String(number)
                    }
                }
            }
        }

        private enum CodingKeys: CodingKey { case command, type, context, arguments, fallbackText, extensionName, ownerOrAuthorName }
        package init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            command = try values.decode(String.self, forKey: .command)
            extensionName = try values.decodeIfPresent(String.self, forKey: .extensionName)
            ownerOrAuthorName = try values.decodeIfPresent(String.self, forKey: .ownerOrAuthorName)
            type = try values.decode(LaunchType.self, forKey: .type)
            context = try values.decodeIfPresent(String.self, forKey: .context)
            fallbackText = try values.decodeIfPresent(String.self, forKey: .fallbackText)
            arguments = try values.decodeIfPresent([String: Argument].self, forKey: .arguments)?.mapValues(\.text)
        }

        private var ancestors: [String] = []

        func forwarding(from source: String, invocation: Input, trial: Bool) -> Self? {
            guard invocation.valid, invocation.type == .userInitiated,
                  invocation.depth == invocation.ancestors.count, invocation.depth < Input.maxHops,
                  trial || !invocation.forwarded, !invocation.ancestors.contains(source) else { return nil }
            var result = self
            result.ancestors = invocation.ancestors + [source]
            return result
        }

        package var input: Input {
            var next = Input(type: type, context: context, fallbackText: fallbackText, forwarded: true)
            next.ancestors = ancestors
            next.depth = max(1, ancestors.count)
            return next
        }
        var valid: Bool {
            (extensionName.map(Self.identifier) ?? true)
                && (ownerOrAuthorName.map(Self.identifier) ?? true)
                && (ownerOrAuthorName == nil || extensionName != nil)
                && Self.identifier(command) && input.valid && (arguments?.count ?? 0) <= 16
                && (arguments?.allSatisfy { Self.identifier($0.key) && $0.value.utf8.count <= 256 } ?? true)
        }
        // Resolve only unambiguous, host-supplied command identities.
        package func target(source: String, candidates: [String]) -> String? {
            guard valid else { return nil }
            let prefix = source.split(separator: "/").dropLast().joined(separator: "/")
            guard let extensionName else {
                let id = prefix + "/" + command
                return id != source && !ancestors.contains(id) && candidates.contains(id) ? id : nil
            }
            let matches = candidates.filter { id in
                let parts = id.split(separator: "/", omittingEmptySubsequences: false)
                return parts.count == 3 && parts[0].hasPrefix("extension:raycast:") &&
                    parts[1] == extensionName && parts[2] == command &&
                    (ownerOrAuthorName == nil || parts[0] == "extension:raycast:" + (ownerOrAuthorName ?? ""))
            }
            guard matches.count == 1, matches[0] != source, !ancestors.contains(matches[0]) else { return nil }
            return matches[0]
        }

        static func identifier(_ value: String) -> Bool {
            !value.isEmpty && value.utf8.count <= 96 && value.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
            }
        }
    }

    package struct Metadata: Decodable, Sendable {
        package let subtitle: String?
        var valid: Bool { (subtitle?.utf8.count ?? 0) <= 256 && subtitle?.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) != true }
    }

    package struct Link: Sendable {
        package let commandID: String
        package let input: Input
        package let arguments: [String: String]

        package static func parse(_ url: URL) -> Self? {
            guard url.scheme?.lowercased() == "keylane" else { return nil }
            return parseExtensionURL(url, installedIDs: [])
        }

        package enum Destination {
            case command(Link)
            case unavailable
            case launcher
        }

        package static func destination(_ url: URL, installedIDs: [String]) -> Destination? {
            guard let scheme = url.scheme?.lowercased(),
                  ["keylane", "raycast", "com.raycast"].contains(scheme) else { return nil }
            guard url.host == "extensions" else { return scheme == "keylane" ? nil : .launcher }
            guard let link = parseExtensionURL(url, installedIDs: installedIDs),
                  installedIDs.contains(link.commandID) else { return .unavailable }
            return .command(link)
        }

        // Recognize explicitly delivered links without competing for Raycast's
        // scheme registration or opening arbitrary URLs in another application.
        package static func parseExtensionURL(_ url: URL, installedIDs: [String]) -> Self? {
            guard url.absoluteString.utf8.count <= 8192,
                  let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  ["keylane", "raycast", "com.raycast"].contains(parts.scheme?.lowercased() ?? ""), parts.host == "extensions",
                  parts.user == nil, parts.password == nil, parts.fragment == nil, parts.port == nil else { return nil }
            let path = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
            guard (3...4).contains(path.count), path[0].isEmpty,
                  path.dropFirst().allSatisfy({ Launch.identifier(String($0)) }) else { return nil }
            var fields: [String: String] = [:]
            for item in parts.queryItems ?? [] {
                let name = item.name == "launchContext" ? "context" : item.name
                guard ["launchType", "context", "arguments", "fallbackText", "source"].contains(name),
                      let value = item.value, fields.updateValue(value, forKey: name) == nil else { return nil }
            }
            guard fields["source"] == nil || fields["source"] == "webstore" else { return nil }
            guard (fields["launchType"] ?? "userInitiated") == "userInitiated" else { return nil }
            let input = Input(context: fields["context"], fallbackText: fields["fallbackText"])
            guard input.valid else { return nil }
            var args: [String: String] = [:]
            if let raw = fields["arguments"] {
                guard let decoded = try? JSONDecoder().decode([String: String].self, from: Data(raw.utf8)),
                      decoded.count <= 16, decoded.allSatisfy({ Launch.identifier($0.key) && $0.value.utf8.count <= 256 }) else { return nil }
                args = decoded
            }
            let suffix = path.dropFirst().joined(separator: "/")
            let id: String
            if path.count == 4 {
                // Never redirect a link naming a publisher to a different publisher.
                id = "extension:raycast:" + suffix
            } else {
                // Store install links must not be interpreted as short command links.
                guard fields["source"] == nil else { return nil }
                let matches = installedIDs.filter { candidate in
                    candidate.hasPrefix("extension:raycast:") && candidate.hasSuffix("/" + suffix) &&
                        candidate.split(separator: "/").count == 3
                }
                guard matches.count == 1, let match = matches.first else { return nil }
                id = match
            }
            return Self(commandID: id, input: input, arguments: args)
        }
    }

    static let javascript = javascript(for: .node)
    static func javascript(for profile: MacOSNodeSemantics) -> String {
        #"""
    function reviewedLifecycle(emit, identity) {
      return {
        async launchCommand({ name, type = "userInitiated", context, arguments: args, fallbackText, ownerOrAuthorName, extensionName }) {
          const external = \#(profile.usesTinycastHostSemantics ? "true" : "false") && typeof extensionName === "string" &&
            (extensionName !== identity?.extensionName || (ownerOrAuthorName !== undefined && ownerOrAuthorName !== identity?.ownerOrAuthorName));
          if (!external && ((ownerOrAuthorName !== undefined && ownerOrAuthorName !== identity?.ownerOrAuthorName) ||
              (extensionName !== undefined && extensionName !== identity?.extensionName))) {
            throw new Error("Cross-extension launches are unavailable");
          }
          emit("launchCommand", JSON.stringify({ command: name, type, ...(external ? { extensionName, ownerOrAuthorName } : {}), context: context == null ? undefined : JSON.stringify(context), arguments: args, fallbackText }));
        },
        async updateCommandMetadata({ subtitle }) {
          if (subtitle !== undefined) emit("commandMetadata", JSON.stringify({ subtitle }));
        },
      };
    }
    """#
    }
}
