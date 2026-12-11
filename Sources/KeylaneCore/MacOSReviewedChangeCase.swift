import Foundation

enum MacOSReviewedChangeCase {
    static let slug = "change-case"
    static let revision = "a35d16d7452ec42feaa1a1b7a62ba0fbceaf8ed6"
    static let sdk = "1.104.25"
    private static let prefix = "extension:raycast:erics118/change-case/"
    private static let names = [
        "convert-camel-case", "convert-capital-case", "convert-constant-case",
        "convert-dot-case", "convert-header-case", "convert-lower-case",
        "convert-lower-first", "convert-no-case", "convert-kebab-case",
        "convert-kebab-upper-case", "convert-pascal-case", "convert-pascal-snake-case",
        "convert-path-case", "convert-random-case", "convert-sentence-case",
        "convert-snake-case", "convert-alternating-case", "convert-swap-case",
        "convert-title-case", "convert-upper-case", "convert-upper-first",
    ]
    private static let entryPaths = Set(names.map { "src/" + $0 + ".ts" })
    private static let commandIDs = Set(names.map { prefix + $0 })
    private static let grants: Set<String> = ["desktop.selection.transform", "clipboard.text.read", "clipboard.write",
        "clipboard.paste", "preferences.read", "feedback.toast", "navigation.popToRoot"]

    static let entries: [MacOSReviewedRaycastCommand.Entry] = names.map {
        .init(slug: slug, revision: revision, apiVersion: sdk, commandID: prefix + $0,
              argument: nil, capabilities: grants)
    }

    static func supports(_ command: RaycastExtensionManifest.Command) -> Bool {
        commandIDs.contains(command.id) && command.mode == .noView && command.disabledByDefault
            && command.backgroundIntervalSeconds == nil && command.arguments.isEmpty && entryPaths.contains(command.entry)
    }

    static func permitsOptIn(_ command: RaycastExtensionManifest.Command, source: RaycastStoreSource) -> Bool {
        source.slug == slug && source.revision == revision && supports(command)
    }

    static func snapshot(for source: RaycastStoreSource) throws -> RaycastStoreSnapshot {
        guard source.slug == slug, source.revision == revision else { throw RaycastStoreArtifactSeal.Failure.identity }
        let treeSHA = "6d6273f64968d8dfe69a5d4ef0bfd8cee712b3e1"
        let tree = """
        {"sha":"\(treeSHA)","truncated":false,"tree":[
        {"path":".gitignore","mode":"100644","type":"blob","sha":"84fc7188f5137d9f72743561e242133d2ae0d431","size":252},
        {"path":".prettierrc","mode":"100644","type":"blob","sha":"fc0f5030683fa6196d08943646300755fce2f207","size":48},
        {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"b56c75fcbe21a15e729727000e705b926af32ed8","size":6069},
        {"path":"README.md","mode":"100644","type":"blob","sha":"3f0e552528441d351d47a07e40e97fec6707629c","size":1431},
        {"path":"assets","mode":"040000","type":"tree","sha":"b8a248ba78ee745de01f100e2cea180c81a281da"},
        {"path":"assets/command-icon.png","mode":"100644","type":"blob","sha":"fe0a49fe90dc5c2093f9b71eed5823be3a93f96d","size":218405},
        {"path":"eslint.config.js","mode":"100644","type":"blob","sha":"50f86489f3b2d929d43469860699ca4ca5f86709","size":165},
        {"path":"metadata","mode":"040000","type":"tree","sha":"6be5ea5a3f0ec4e7607ecf4759f57578417c14d4"},
        {"path":"metadata/change-case-1.png","mode":"100644","type":"blob","sha":"4ec0c93f5b857609ae24a2038b58c4f4cfd24fb3","size":1704200},
        {"path":"metadata/change-case-2.png","mode":"100644","type":"blob","sha":"ff771c1569468d4c01578e8b3373187943ff9e5f","size":1729088},
        {"path":"metadata/change-case-3.png","mode":"100644","type":"blob","sha":"29c8ec849e87e444068efd028beb0c5998d7a811","size":1733543},
        {"path":"package-lock.json","mode":"100644","type":"blob","sha":"6a2ea29bd8e348f122628f37b3d316120c6de100","size":107301},
        {"path":"package.json","mode":"100644","type":"blob","sha":"ab7321a104e1e420effd31f6c95c14d97cc1e318","size":14137},
        {"path":"src","mode":"040000","type":"tree","sha":"221f07c38e6e4a10d29e1235ba2556a5f914d471"},
        {"path":"src/cases.ts","mode":"100644","type":"blob","sha":"dfbd96660283f79a8b31de13f9ec27a0735f182d","size":3721},
        {"path":"src/change-case.tsx","mode":"100644","type":"blob","sha":"ad6bea159dc1bf23e7b979e2bb781e8c6cee0dfb","size":11249},
        {"path":"src/convert-alternating-case.ts","mode":"100644","type":"blob","sha":"5ff6cdf7c1558ac2c6088cc47f1609253c150cba","size":94},
        {"path":"src/convert-camel-case.ts","mode":"100644","type":"blob","sha":"dfdf1b082869a837db84902dc66c980c5725cdf2","size":88},
        {"path":"src/convert-capital-case.ts","mode":"100644","type":"blob","sha":"ca9bfa48bdebb3d81a074f54dc44177f779e91ed","size":90},
        {"path":"src/convert-constant-case.ts","mode":"100644","type":"blob","sha":"49ddd404e6bf56c4c01555f5fdcd54b3a47c21fa","size":91},
        {"path":"src/convert-dot-case.ts","mode":"100644","type":"blob","sha":"9a9656eb86196a373cb7304c4897ed2581585f70","size":86},
        {"path":"src/convert-header-case.ts","mode":"100644","type":"blob","sha":"853e450775054252d979497978936d1d439e2a51","size":89},
        {"path":"src/convert-kebab-case.ts","mode":"100644","type":"blob","sha":"7e740f81543bc78b2074841794b38ca4c833bc64","size":88},
        {"path":"src/convert-kebab-upper-case.ts","mode":"100644","type":"blob","sha":"6588a02e32d7933ac5485886ea0399d3287a5a1d","size":94},
        {"path":"src/convert-lower-case.ts","mode":"100644","type":"blob","sha":"db3b0c780fd7aa440ac6c10ef3815fe0e66fe127","size":88},
        {"path":"src/convert-lower-first.ts","mode":"100644","type":"blob","sha":"2c4313eaa53c29e2e5dff8393f2d0d0041c769a8","size":89},
        {"path":"src/convert-no-case.ts","mode":"100644","type":"blob","sha":"8a6704a33ab5ba5b8d147898fb6484a9fe7743dd","size":85},
        {"path":"src/convert-pascal-case.ts","mode":"100644","type":"blob","sha":"0fd1882cb7d3baa47e9f70e2e69d4791f984f979","size":89},
        {"path":"src/convert-pascal-snake-case.ts","mode":"100644","type":"blob","sha":"cf3b9b904d84a68a25aa7f6e5fb7ffb92ec0c45c","size":95},
        {"path":"src/convert-path-case.ts","mode":"100644","type":"blob","sha":"22ae4a43930a693b3b8b6e3a40dac6b029505d9d","size":87},
        {"path":"src/convert-random-case.ts","mode":"100644","type":"blob","sha":"761d6196f0b1e396c0836d5724e17e0320a5d5c1","size":89},
        {"path":"src/convert-sentence-case.ts","mode":"100644","type":"blob","sha":"c367c41091051197c0b080868b5f9680c8b3ac83","size":91},
        {"path":"src/convert-snake-case.ts","mode":"100644","type":"blob","sha":"16e911d12e85f589f93e68e441799219171f8404","size":88},
        {"path":"src/convert-swap-case.ts","mode":"100644","type":"blob","sha":"54bf32d81a0b5c8a3213a5aeb728be7334d104b2","size":87},
        {"path":"src/convert-title-case.ts","mode":"100644","type":"blob","sha":"8af126ee0680b46912ef72fc3ed5ec4986ce3084","size":88},
        {"path":"src/convert-upper-case.ts","mode":"100644","type":"blob","sha":"9a56fb26253491f29b647175a38c2ab836aa6ecc","size":88},
        {"path":"src/convert-upper-first.ts","mode":"100644","type":"blob","sha":"4e9b136307c2bc9b98c9955d73f13313397f568a","size":89},
        {"path":"src/customCases.ts","mode":"100644","type":"blob","sha":"270a2ecc5f75a2793497de7efa9fbe401186e17a","size":2821},
        {"path":"src/no-view.ts","mode":"100644","type":"blob","sha":"c16d5683c38422592ce1e755eb4be8857fac4701","size":996},
        {"path":"src/utils.ts","mode":"100644","type":"blob","sha":"e21b0db9daa2b8b552d604a6f2b283d0a12eb7e5","size":774},
        {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"d33dd46c4812d02483f2ac2e7969afc30c10f355","size":409}
        ]}
        """
        return try .init(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(tree.utf8))
    }

    /// Only the verified upstream dispatcher is replaced. Retain the original
    /// lock, dependencies and converters, but never read both text sources eagerly.
    static func buildFiles(_ files: [MacOSExtensionBuild.File], entries: [String],
                           source: RaycastStoreSource) throws -> [MacOSExtensionBuild.File] {
        guard source.slug == slug, source.revision == revision else { return files }
        let pin = try snapshot(for: source)
        let path = "src/utils.ts"
        guard !entries.isEmpty, Set(entries).isSubset(of: entryPaths),
              let original = files.first(where: { $0.path == path }),
              pin.files.first(where: { $0.path == path })?.verifies(original.body) == true,
              let text = String(data: original.body, encoding: .utf8) else {
            throw RaycastStoreArtifactSeal.Failure.integrity
        }
        let signature = "export async function readContent(preferredSource: string): Promise<string> {"
        let sections = text.components(separatedBy: signature)
        guard sections.count == 2 else { throw RaycastStoreArtifactSeal.Failure.integrity }
        let replacement = sections[0] + signature + """

          const readClipboard = async () => {
            try { return (await Clipboard.readText()) ?? ""; }
            catch { return ""; }
          };
          const sources = preferredSource === "clipboard"
            ? [readClipboard, getSelection] : [getSelection, readClipboard];
          for (const read of sources) {
            const text = await read();
            if (text) return text;
          }
          throw new NoTextError();
        }
        """
        return files.map { $0.path == path ? .init(path: path, body: Data(replacement.utf8)) : $0 }
    }
}
