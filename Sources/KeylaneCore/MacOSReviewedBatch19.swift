import Foundation

enum MacOSReviewedBatch19 {
    static let revision = "a35d16d7452ec42feaa1a1b7a62ba0fbceaf8ed6"
    static let base64 = "base64"
    static let slugify = "slugify"
    static let slugifyCommandID = "extension:raycast:unreadablename/slugify/slugify"
    private static let sdk = "1.104.25"

    static let entries: [MacOSReviewedRaycastCommand.Entry] = ["encode", "decode"].map { command in
        .init(slug: base64, revision: revision, apiVersion: sdk,
              commandID: "extension:raycast:DanielSinclair/base64/" + command, argument: nil,
              capabilities: [MacOSClipboardTextTransform.capability, MacOSNoViewCapabilities.clipboard,
                             MacOSNoViewCapabilities.toast, MacOSNoViewCapabilities.closeWindow])
    } + [
        .init(slug: slugify, revision: revision, apiVersion: sdk, commandID: slugifyCommandID, argument: "strict",
              capabilities: [MacOSClipboardTextTransform.capability, MacOSNoViewCapabilities.clipboard,
                             MacOSNoViewCapabilities.toast], optionalTrailingArgumentCount: 1,
              argumentChoices: [.init(value: "1", title: "严格"), .init(value: "0", title: "非严格")])
    ]

    /// Only the two reviewed no-view commands run; their import graph does
    /// not use the view's @raycast/utils dependency. Bind this exception to
    /// the entire pin, including manifest and lock. Do not prune transitively.
    static func omitsBase64ViewDependency(_ package: RaycastStoreSourcePackage) -> Bool {
        guard package.source.slug == base64, let pin = try? snapshot(for: package.source),
              package.files.count == pin.files.count else { return false }
        return pin.files.allSatisfy { file in package.files[file.path].map(file.verifies) == true }
    }

    static func buildFiles(_ files: [MacOSExtensionBuild.File], entries: [String],
                           source: RaycastStoreSource) throws -> [MacOSExtensionBuild.File] {
        guard source.slug == base64, source.revision == revision else { return files }
        let selected = Set(entries).intersection(["src/encode.tsx", "src/decode.tsx"])
        let pinned = try snapshot(for: source)
        guard !selected.isEmpty, selected.isSubset(of: Set(files.map(\.path))) else {
            throw RaycastStoreArtifactSeal.Failure.integrity
        }
        let input = "const { text: clipboard } = await Clipboard.read();"
        let rejectEmpty = "if (typeof clipboard !== 'string' || clipboard.length === 0) throw new Error('Clipboard has no text');"
        return try files.map { file in
            guard selected.contains(file.path) else { return file }
            guard pinned.files.first(where: { $0.path == file.path })?.verifies(file.body) == true,
                  let text = String(data: file.body, encoding: .utf8),
                  text.components(separatedBy: input).count == 2
            else { throw RaycastStoreArtifactSeal.Failure.integrity }
            return .init(path: file.path, body: Data(text.replacingOccurrences(of: input, with: input + "\n" + rejectEmpty).utf8))
        }
    }

    static func snapshot(for source: RaycastStoreSource) throws -> RaycastStoreSnapshot {
        guard source.revision == revision else { throw RaycastStoreArtifactSeal.Failure.identity }
        if source.slug == slugify { return try slugifySnapshot(source) }
        guard source.slug == base64 else { throw RaycastStoreArtifactSeal.Failure.identity }
        let treeSHA = "451e456ea54e2e1b50fe94196116fce15c962323"
        let body = """
        {"sha":"\(treeSHA)","truncated":false,"tree":[
        {"path":".gitignore","mode":"100644","type":"blob","sha":"84fc7188f5137d9f72743561e242133d2ae0d431","size":252},
        {"path":".prettierrc","mode":"100644","type":"blob","sha":"fc0f5030683fa6196d08943646300755fce2f207","size":48},
        {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"20fa7fa29f6cd97c5113a3ded524c7362397a00d","size":875},
        {"path":"README.md","mode":"100644","type":"blob","sha":"a14af4ebd752b062f40d2e4634991899351773c6","size":511},
        {"path":"assets","mode":"040000","type":"tree","sha":"cd19a1bf317149368bed236863f9900b4aa5cb71"},
        {"path":"assets/command-icon.png","mode":"100644","type":"blob","sha":"e5d269c94f0e4de182af55bb93fd242f99413131","size":80527},
        {"path":"eslint.config.mjs","mode":"100644","type":"blob","sha":"6529f544746dc44ade55ba4e12f9d1d8b5d29c2f","size":147},
        {"path":"metadata","mode":"040000","type":"tree","sha":"76198d12435f1c8d415893e9b94ee9f3cd29d533"},
        {"path":"metadata/base64-1.png","mode":"100644","type":"blob","sha":"b5fff6b7d46d30aec2c032af0072a223dfa0b2d7","size":1342634},
        {"path":"metadata/base64-2.png","mode":"100644","type":"blob","sha":"30c659f8685d50004e34d6b0334d5487ac2c7319","size":1349934},
        {"path":"metadata/base64-3.png","mode":"100644","type":"blob","sha":"7fefdf870baa1a9492ad76f44ce7422c207ab072","size":1343164},
        {"path":"metadata/base64-4.png","mode":"100644","type":"blob","sha":"ab7fc2580338c8678775fc62f73b50f67d0912e7","size":1350764},
        {"path":"metadata/base64-5.png","mode":"100644","type":"blob","sha":"3cc6bc4246eaef1d89322061fb69fd4364043734","size":1353211},
        {"path":"package-lock.json","mode":"100644","type":"blob","sha":"67b289be07daf49ad9516d203d4aa099471123e4","size":103094},
        {"path":"package.json","mode":"100644","type":"blob","sha":"70e430bf8ab6c9ff2792998dd4e093ae8a441fbb","size":2382},
        {"path":"src","mode":"040000","type":"tree","sha":"f2ad2e3654ca86280bf4cf077c53529076692f07"},
        {"path":"src/decode.tsx","mode":"100644","type":"blob","sha":"0ca6d4092badd92d5e4e2e96fbd19eaf20477015","size":414},
        {"path":"src/encode.tsx","mode":"100644","type":"blob","sha":"5af7e74abf2e4b906aa0c3f8bca562a40cbfc65f","size":341},
        {"path":"src/index.tsx","mode":"100644","type":"blob","sha":"1957096e21444bd1d4ff66f1e65e5b056f3b1385","size":3168},
        {"path":"src/tools","mode":"040000","type":"tree","sha":"f44c7928365992df1a6d863b58c3b3a584c8d584"},
        {"path":"src/tools/base64-decode.ts","mode":"100644","type":"blob","sha":"15351da4538149a2f15bfad5b02dc771d3c740c5","size":128},
        {"path":"src/tools/base64-encode.ts","mode":"100644","type":"blob","sha":"5b1360ee801d2b86295ceb855c00af690e2f1e30","size":122},
        {"path":"src/util","mode":"040000","type":"tree","sha":"6ed8e646ffbcebd89bcf07435be3f3eda368aa64"},
        {"path":"src/util/index.ts","mode":"100644","type":"blob","sha":"5836c1e9d34d01ef96a6ee61c6d2d028b41ef722","size":490},
        {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"597cf1fc20485342cff571d760d692b6d966eec9","size":411}
        ]}
        """
        return try RaycastStoreSnapshot(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(body.utf8))
    }
    private static func slugifySnapshot(_ source: RaycastStoreSource) throws -> RaycastStoreSnapshot {
        let treeSHA = "2548ffcb5a2091c9f1c6498eff35c0a9218ee400"
        let body = """
        {"sha":"\(treeSHA)","truncated":false,"tree":[
        {"path":".eslintrc.json","mode":"100644","type":"blob","sha":"e6258e11d914332362f1d501cb01a7163c1cf29a","size":46},
        {"path":".gitignore","mode":"100644","type":"blob","sha":"ec47e1f86b7d99657c5193f32ca9731e67dc8b00","size":506},
        {"path":".prettierrc","mode":"100644","type":"blob","sha":"b7d51e04aa8d3cd8c5ae5c1c1d701bfee1e6c361","size":47},
        {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"ddcb442463701b099bfb4491273764c361c09e67","size":299},
        {"path":"LICENSE","mode":"100644","type":"blob","sha":"4449eab05c82d4d7a8019371e43237f01c515ad2","size":1076},
        {"path":"README.md","mode":"100644","type":"blob","sha":"31274b845eddda6bab6e25e789ac578c22c1c61c","size":373},
        {"path":"assets","mode":"040000","type":"tree","sha":"6a4694dc15ba51b98185775e857a0ca2d5ca368d"},
        {"path":"assets/slugify.png","mode":"100644","type":"blob","sha":"0f8fcb3cb3aa7cf8119787290219effa3d8d3229","size":61961},
        {"path":"metadata","mode":"040000","type":"tree","sha":"5225127d77091d098323c7e448b2f6bf24521bdb"},
        {"path":"metadata/slugify-1.png","mode":"100644","type":"blob","sha":"c918272491fef41dd5475e450edc15ae1d3bd11f","size":1236311},
        {"path":"metadata/slugify-2.png","mode":"100644","type":"blob","sha":"e35a05531ef60ed818fad619750c9f492ce846e2","size":1271585},
        {"path":"package-lock.json","mode":"100644","type":"blob","sha":"f520e9fe22ee93e902971dc1108213de109f6409","size":105359},
        {"path":"package.json","mode":"100644","type":"blob","sha":"a05127e9ba76511fb59a90a44cd4115d68fd111c","size":2148},
        {"path":"src","mode":"040000","type":"tree","sha":"4fa80685a71e83e791717b1665240781b347d372"},
        {"path":"src/index.tsx","mode":"100644","type":"blob","sha":"12961cab85cfe5680315ee3b3c2c2e21989b34b7","size":3481},
        {"path":"src/slugify.tsx","mode":"100644","type":"blob","sha":"1f107b1d980993c29d2e0bc55b8631dba6fa9f34","size":623},
        {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"9ac1d9769929e73e8f0e59f764a1036c607477f7","size":408}
        ]}
        """
        return try .init(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(body.utf8))
    }
}
