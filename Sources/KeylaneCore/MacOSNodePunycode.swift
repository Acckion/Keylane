import Foundation

/// Exposes the independently licensed, integrity-pinned Punycode dependency already staged for URLs.
enum MacOSNodePunycode {
    static let root = "node_modules/@keylane/node-punycode"
    static let path = root + "/index.js"
    static func file(retainingLicense license: Data) throws -> MacOSExtensionBuild.File {
        guard license.count <= 32_768, let notice = String(data: license, encoding: .utf8),
              !notice.isEmpty, !notice.contains("*/") else {
            throw RaycastStoreDependencyArchive.Failure.integrity
        }
        let header = "/*!\n" + notice + "\n*/\n"
        return .init(path: path, body: Data((header + source).utf8))
    }
    private static let source = #"""
import punycode from '@keylane/node-url/node_modules/punycode/punycode.es6.js';
export const { version, ucs2, decode, encode, toASCII } = punycode;
// Domain labels are case-insensitive; normalize only ACE labels before conversion.
export function toUnicode(domain) {
  const parts = domain.split('@');
  const prefix = parts.length > 1 ? parts[0] + '@' : '';
  const host = parts.length > 1 ? parts[1] : parts[0];
  const normalized = host.split(/[.。．｡]/).map(label => /^xn--/i.test(label) ? label.toLowerCase() : label).join('.');
  return prefix + punycode.toUnicode(normalized);
}
export default Object.freeze({ version, ucs2, decode, encode, toASCII, toUnicode });
"""#
}
