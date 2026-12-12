import Foundation

package enum MacOSReviewedCommandLifecycle {
    package enum LaunchType: String, Codable, Sendable { case userInitiated, background }

    package struct Input: Codable, Equatable, Sendable {
        package var type: LaunchType = .userInitiated
        package var context: String?
        package var fallbackText: String?
        var depth = 0

        package init(type: LaunchType = .userInitiated, context: String? = nil, fallbackText: String? = nil, forwarded: Bool = false) {
            self.type = type; self.context = context; self.fallbackText = fallbackText; self.depth = forwarded ? 1 : 0
        }

        package var forwarded: Bool { depth > 0 }

        package var valid: Bool {
            (0...1).contains(depth) && (context.map(Self.validContext) ?? true) && (fallbackText?.utf8.count ?? 0) <= 512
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
        package let type: LaunchType
        package let context: String?
        package let arguments: [String: String]?
        package let fallbackText: String?
        package var input: Input { .init(type: type, context: context, fallbackText: fallbackText, forwarded: true) }
        var valid: Bool {
            Self.identifier(command) && input.valid && (arguments?.count ?? 0) <= 16
                && (arguments?.allSatisfy { Self.identifier($0.key) && $0.value.utf8.count <= 256 } ?? true)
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
            guard url.absoluteString.utf8.count <= 8192,
                  let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  parts.scheme?.lowercased() == "keylane", parts.host == "extensions",
                  parts.user == nil, parts.password == nil, parts.fragment == nil, parts.port == nil else { return nil }
            let path = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false)
            guard path.count == 4, path[0].isEmpty,
                  path.dropFirst().allSatisfy({ Launch.identifier(String($0)) }) else { return nil }
            var fields: [String: String] = [:]
            for item in parts.queryItems ?? [] {
                guard ["launchType", "context", "arguments", "fallbackText"].contains(item.name),
                      let value = item.value, fields.updateValue(value, forKey: item.name) == nil else { return nil }
            }
            guard (fields["launchType"] ?? "userInitiated") == "userInitiated" else { return nil }
            let input = Input(context: fields["context"], fallbackText: fields["fallbackText"])
            guard input.valid else { return nil }
            var args: [String: String] = [:]
            if let raw = fields["arguments"] {
                guard let decoded = try? JSONDecoder().decode([String: String].self, from: Data(raw.utf8)),
                      decoded.count <= 16, decoded.allSatisfy({ Launch.identifier($0.key) && $0.value.utf8.count <= 256 }) else { return nil }
                args = decoded
            }
            return Self(commandID: "extension:raycast:" + path.dropFirst().joined(separator: "/"), input: input, arguments: args)
        }
    }

    static let javascript = #"""
    function reviewedLifecycle(emit, identity) {
      return {
        async launchCommand({ name, type = "userInitiated", context, arguments: args, fallbackText, ownerOrAuthorName, extensionName }) {
          if ((ownerOrAuthorName !== undefined && ownerOrAuthorName !== identity?.ownerOrAuthorName) ||
              (extensionName !== undefined && extensionName !== identity?.extensionName)) {
            throw new Error("Cross-extension launches are unavailable");
          }
          emit("launchCommand", JSON.stringify({ command: name, type, context: context == null ? undefined : JSON.stringify(context), arguments: args, fallbackText }));
        },
        async updateCommandMetadata({ subtitle }) {
          if (subtitle !== undefined) emit("commandMetadata", JSON.stringify({ subtitle }));
        },
      };
    }
    """#
}
