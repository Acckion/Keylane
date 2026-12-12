import Foundation

package struct MacOSOAuthRequest: Sendable {
    private enum Failure: Error { case invalidRequest, invalidCallback }
    package let url: URL
    package let callbackScheme: String
    private let state: String

    package init(_ raw: String) throws {
        guard raw.utf8.count <= 32768, !raw.contains("\\"),
              let url = URL(string: raw, encodingInvalidCharacters: false),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https", parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.percentEncodedHost?.contains("%") == false,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              let fields = Self.parameters(parts), fields["response_type"] == "code",
              fields["code_challenge_method"] == "S256",
              let challenge = fields["code_challenge"], challenge.utf8.count == 43,
              Self.base64URL(challenge)?.count == 32,
              let client = fields["client_id"], !client.trimmingCharacters(in: .whitespaces).isEmpty,
              let state = fields["state"], !state.trimmingCharacters(in: .whitespaces).isEmpty
        else { throw Failure.invalidRequest }

        switch fields["redirect_uri"] {
        case "https://raycast.com/redirect?packageName=Extension":
            // The web relay selects its destination using the state envelope.
            guard let data = Self.base64URL(state),
                  let envelope = try? JSONDecoder().decode([String: String].self, from: data),
                  envelope["scheme"] == "raycast", envelope["nonce"]?.isEmpty == false
            else { throw Failure.invalidRequest }
            callbackScheme = "raycast"
        case "raycast://oauth?package_name=Extension":
            callbackScheme = "raycast"
        case "com.raycast:/oauth", "com.raycast:/oauth?package_name=Extension":
            callbackScheme = "com.raycast"
        default:
            throw Failure.invalidRequest
        }
        self.url = url
        self.state = state
    }

    package func validate(_ callback: URL) throws -> String {
        let target = callbackScheme == "raycast" ? "raycast://oauth?" : "com.raycast:/oauth?"
        guard callback.baseURL == nil, callback.absoluteString.utf8.count <= 8192,
              callback.absoluteString.hasPrefix(target),
              let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.fragment == nil, let fields = Self.parameters(parts),
              fields["error"] == nil, fields["package_name"].map({ $0 == "Extension" }) ?? true,
              let returned = fields["state"], returned.utf8.elementsEqual(state.utf8),
              let code = fields["code"], !code.trimmingCharacters(in: .whitespaces).isEmpty
        else { throw Failure.invalidCallback }
        return callback.absoluteString
    }

    // OAuth uses form encoding. Split before decoding, preserving escaped '+' and '&'.
    private static func parameters(_ parts: URLComponents) -> [String: String]? {
        guard let query = parts.percentEncodedQuery else { return nil }
        var result = [String: String]()
        for pair in query.split(separator: "&", omittingEmptySubsequences: false) {
            let fields = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2,
                  let name = decode(fields[0]), !name.isEmpty, result[name] == nil,
                  let value = decode(fields[1]) else { return nil }
            result[name] = value
        }
        return result
    }

    private static func decode(_ input: Substring) -> String? {
        guard let value = input.replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return value
    }

    private static func base64URL(_ value: String) -> Data? {
        let raw = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard !raw.contains("="), !value.contains("+"), !value.contains("/") else { return nil }
        let padded = raw + String(repeating: "=", count: (4 - raw.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), data.base64EncodedString() == padded else { return nil }
        return data
    }
}
