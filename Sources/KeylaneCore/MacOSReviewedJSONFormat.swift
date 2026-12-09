import Foundation

enum MacOSReviewedJSONFormat {
    static let slug = "json-format"
    static let revision = "e38232e713cc42a58cac81b8d3af9261fd1624e5"
    static let sdk = "1.81.2"
    static let entry = MacOSReviewedRaycastCommand.Entry(mode: .view, slug: slug, revision: revision, apiVersion: sdk,
        commandID: "extension:raycast:destiner/json-format/formatToJsonValue", argument: nil,
        capabilities: ["view.render", "storage.request", "clipboard.write"])

    static func snapshot(for source: RaycastStoreSource) throws -> RaycastStoreSnapshot {
        guard source.slug == slug, source.revision == revision else { throw RaycastStoreArtifactSeal.Failure.identity }
        let treeSHA = "362e0308e4e4207397f7e2e514aeeedb0c484cf5"
        let tree = """
        {"sha":"\(treeSHA)","truncated":false,"tree":[
        {"path":".eslintrc.json","mode":"100644","type":"blob","sha":"e6258e11d914332362f1d501cb01a7163c1cf29a","size":46,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/e6258e11d914332362f1d501cb01a7163c1cf29a"},
        {"path":".gitignore","mode":"100644","type":"blob","sha":"065518417eff916e6b1b65dd8ebdf067bfe1ef6e","size":251,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/065518417eff916e6b1b65dd8ebdf067bfe1ef6e"},
        {"path":".prettierrc","mode":"100644","type":"blob","sha":"fc0f5030683fa6196d08943646300755fce2f207","size":48,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/fc0f5030683fa6196d08943646300755fce2f207"},
        {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"e2c4163292a72a0d17b84d54a13191e33b7bd08d","size":2316,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/e2c4163292a72a0d17b84d54a13191e33b7bd08d"},
        {"path":"README.md","mode":"100644","type":"blob","sha":"4cc9b0fe70f0a0baac65a5de6efe30dad6c76208","size":1072,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/4cc9b0fe70f0a0baac65a5de6efe30dad6c76208"},
        {"path":"assets","mode":"040000","type":"tree","sha":"23e1f1259e9d1f7055d9423f5cec777bfdcbfe11","url":"https://api.github.com/repos/raycast/extensions/git/trees/23e1f1259e9d1f7055d9423f5cec777bfdcbfe11"},
        {"path":"assets/command-icon.png","mode":"100644","type":"blob","sha":"d4c0b00716240fd077f71e6a2787ca7b26d8ebf4","size":237176,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/d4c0b00716240fd077f71e6a2787ca7b26d8ebf4"},
        {"path":"metadata","mode":"040000","type":"tree","sha":"c49eeddfefe1fe06b5f864e51788844fc7b90866","url":"https://api.github.com/repos/raycast/extensions/git/trees/c49eeddfefe1fe06b5f864e51788844fc7b90866"},
        {"path":"metadata/json-format-1.png","mode":"100644","type":"blob","sha":"ae9070460e1c7283b4cbcf9f363be801cad8050d","size":2055181,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/ae9070460e1c7283b4cbcf9f363be801cad8050d"},
        {"path":"metadata/json-format-2.png","mode":"100644","type":"blob","sha":"9323fb838ac32cedbfff17593020830e59e3581a","size":2130318,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/9323fb838ac32cedbfff17593020830e59e3581a"},
        {"path":"metadata/json-format-3.png","mode":"100644","type":"blob","sha":"88f605380b39c702a546a61e88338bea2a7ff2f5","size":1988565,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/88f605380b39c702a546a61e88338bea2a7ff2f5"},
        {"path":"package-lock.json","mode":"100644","type":"blob","sha":"1d570bdfd0fa422a51562484f863345ffff5edab","size":97879,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/1d570bdfd0fa422a51562484f863345ffff5edab"},
        {"path":"package.json","mode":"100644","type":"blob","sha":"12c13bf16ff0f5d1b77472583091c1515be387c7","size":3483,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/12c13bf16ff0f5d1b77472583091c1515be387c7"},
        {"path":"src","mode":"040000","type":"tree","sha":"8ef7d960c9fa1117e86b2689374858f5a6bb2001","url":"https://api.github.com/repos/raycast/extensions/git/trees/8ef7d960c9fa1117e86b2689374858f5a6bb2001"},
        {"path":"src/formatClipboard.tsx","mode":"100644","type":"blob","sha":"817cb39adfa538f41caa184f85ccf87b6b02caa3","size":253,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/817cb39adfa538f41caa184f85ccf87b6b02caa3"},
        {"path":"src/formatJsonLines.tsx","mode":"100644","type":"blob","sha":"b41256d035ed3d3f3f256de03cc4a1de9f3b3937","size":1483,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/b41256d035ed3d3f3f256de03cc4a1de9f3b3937"},
        {"path":"src/formatSelection.tsx","mode":"100644","type":"blob","sha":"618520a1475e15874e92321f13855fa39095b883","size":248,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/618520a1475e15874e92321f13855fa39095b883"},
        {"path":"src/formatSelectionAndShow.tsx","mode":"100644","type":"blob","sha":"2c6a674020887f0574a575c367545070bbf4e98e","size":423,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/2c6a674020887f0574a575c367545070bbf4e98e"},
        {"path":"src/formatToJsonValue.tsx","mode":"100644","type":"blob","sha":"b66daf7253d5ec33bccf7e92f36ba8fa9ac8943f","size":920,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/b66daf7253d5ec33bccf7e92f36ba8fa9ac8943f"},
        {"path":"src/formattedJsonDetail.tsx","mode":"100644","type":"blob","sha":"2f88fdd1da3962fb7a338de1190b6ad6f962f557","size":913,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/2f88fdd1da3962fb7a338de1190b6ad6f962f557"},
        {"path":"src/index.tsx","mode":"100644","type":"blob","sha":"61bff5a16e0877e880a1d773106ce2ad8ba5722b","size":1408,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/61bff5a16e0877e880a1d773106ce2ad8ba5722b"},
        {"path":"src/jsonTreeView.tsx","mode":"100644","type":"blob","sha":"05708fec146f5e02c71016d158b1ff85818b3749","size":2304,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/05708fec146f5e02c71016d158b1ff85818b3749"},
        {"path":"src/utils.ts","mode":"100644","type":"blob","sha":"cb60e3b82252a9a1c0eb76f8a071a95da864a013","size":3782,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/cb60e3b82252a9a1c0eb76f8a071a95da864a013"},
        {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"abb15806beca5a20e5408097fbaf39c6c7517129","size":409,"url":"https://api.github.com/repos/raycast/extensions/git/blobs/abb15806beca5a20e5408097fbaf39c6c7517129"}
        ]}
        """
        return try .init(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(tree.utf8))
    }

    /// The single reviewed entry uses the host's useLocalStorage adapter.
    /// js-beautify is reached only from the five excluded entries.
    static func omittedRoots(_ package: RaycastStoreSourcePackage) -> [String: String] {
        guard let pin = try? snapshot(for: package.source), package.files.count == pin.files.count,
              pin.files.allSatisfy({ file in package.files[file.path].map(file.verifies) == true }) else { return [:] }
        return ["@raycast/utils": "1.19.1", "js-beautify": "1.15.4"]
    }
}
