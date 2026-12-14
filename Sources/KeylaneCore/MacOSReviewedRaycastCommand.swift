import Foundation

/// The macOS preview qualifies reviewed commands at pinned official revisions.
package enum MacOSReviewedRaycastCommand {
    package struct Entry: Sendable {
        package struct ArgumentChoice: Sendable {
            package let value: String
            package let title: String
        }

        package var mode: RaycastExtensionManifest.Mode = .noView
        package static let runtimeImport = "@raycast/api"
        package let slug: String
        package let revision: String
        package let apiVersion: String
        package let commandID: String
        package let argument: String?
        package let capabilities: Set<String>
        var additionalArguments: [String] = []
        // Reviewed source only. A manifest or guest cannot supply destinations.
        var networkHosts: Set<String> = []
        package var argumentNames: [String] { argument.map { [$0] + additionalArguments } ?? [] }
        var optionalTrailingArgumentCount: Int? = nil
        package var argumentChoices: [ArgumentChoice] = []
        var localTextArguments = false
        package var promptsForLocalText: Bool { localTextArguments && !argumentNames.isEmpty }
        var requiresLocalContract: Bool {
            localTextArguments
        }
        package var localArgumentHint: String? {
            guard promptsForLocalText else { return nil }
            return argumentNames.enumerated().map { index, name in
                index < argumentCount.lowerBound ? name : name + "（可选）"
            }.joined(separator: " ")
        }
        var argumentContract: MacOSReviewedCommandArguments {
            let optionalCount = optionalTrailingArgumentCount ?? (slug == "lorem-ipsum" || slug == "chmod-lookup" ? argumentNames.count : 0)
            return .init(names: argumentNames, requiredCount: argumentNames.count - optionalCount)
        }
        package var argumentCount: ClosedRange<Int> { argumentContract.count }
        package var argumentIsOptional: Bool { argumentCount.lowerBound == 0 && !argumentNames.isEmpty }
        package func orderedArguments(_ values: [String: String]) -> [String]? {
            guard let ordered = argumentContract.ordered(values) else { return nil }
            if !argumentChoices.isEmpty, let value = ordered.first,
               !argumentChoices.contains(where: { $0.value == value }) { return nil }
            return ordered
        }
        package func namedArguments(_ values: [String]) -> [String: String]? {
            guard let named = argumentContract.named(values), orderedArguments(named) != nil else { return nil }
            return named
        }
        package var argumentLabel: String? {
            guard let argument else { return nil }
            if localTextArguments { return localArgumentHint }
            switch argument {
            case "uuid": return "输入要格式化的 UUID"
            case "typeID": return "输入 TypeID"
            case "strict": return "严格模式"
            case "text": return "输入要转换的文本"
            case "input": return "770 或 rwxrwx---（可选）"
            case "name": return "UUID 名称"
            case "prefix": return "TypeID 前缀"
            default: return "生成数量（可选）"
            }
        }
        func permitsViewArguments(_ fields: [RaycastExtensionManifest.Field]) -> Bool {
            mode == .view && argumentIsOptional && argumentNames.count == 1 &&
                fields.map(\.name) == argumentNames && fields.allSatisfy { $0.type == "text" && $0.required == false }
        }
        package func permitsSafari(source: RaycastStoreSource, capability: String) -> Bool {
            mode == .view && source.slug == slug && source.revision == revision &&
                [MacOSReviewedBrowserSession.tabsCapability, MacOSReviewedBrowserSession.contentCapability].contains(capability) &&
                capabilities.contains(capability)
        }
    }

    package static let entries: [Entry] = [
        .init(slug: "uuid-generator",
              revision: "886cbd73fe377ad1d8f0c17083e6cd4c96748a33",
              apiVersion: "1.93.2",
              commandID: "extension:raycast:jmaeso/uuid-generator/formatUuid",
              argument: "uuid",
              capabilities: ["preferences.read", "feedback.toast", "clipboard.write"]),
        .init(slug: "uuid-generator",
              revision: "886cbd73fe377ad1d8f0c17083e6cd4c96748a33",
              apiVersion: "1.93.2",
              commandID: "extension:raycast:jmaeso/uuid-generator/parseTypeID",
              argument: "typeID",
              capabilities: ["preferences.read", "feedback.toast", "clipboard.write"]),
        .init(slug: "uuid-generator",
              revision: "886cbd73fe377ad1d8f0c17083e6cd4c96748a33",
              apiVersion: "1.93.2",
              commandID: "extension:raycast:jmaeso/uuid-generator/packTypeID",
              argument: "suffix",
              capabilities: ["preferences.read", "feedback.toast", "clipboard.write"],
              additionalArguments: ["uuid"]),
        .init(slug: "silent-mention",
              revision: "6fa104a181b1d68d1b012a363eb5c8f7cfa92409",
              apiVersion: "1.85.2",
              commandID: "extension:raycast:peduarte/silent-mention/copy-zero-width-space",
              argument: nil,
              capabilities: ["feedback.toast", "clipboard.write"]),
        .init(slug: "silent-mention",
              revision: "6fa104a181b1d68d1b012a363eb5c8f7cfa92409",
              apiVersion: "1.85.2",
              commandID: "extension:raycast:peduarte/silent-mention/index",
              argument: "text",
              capabilities: ["feedback.toast", "clipboard.write"]),
        .init(slug: "lorem-ipsum",
              revision: "6fa104a181b1d68d1b012a363eb5c8f7cfa92409",
              apiVersion: "2.12.1",
              commandID: "extension:raycast:AntonNiklasson/lorem-ipsum/markdown",
              argument: nil,
              capabilities: ["preferences.read", "feedback.toast", "clipboard.write", "navigation.close"]),
        .init(slug: "lorem-ipsum",
              revision: "6fa104a181b1d68d1b012a363eb5c8f7cfa92409",
              apiVersion: "2.12.1",
              commandID: "extension:raycast:AntonNiklasson/lorem-ipsum/html",
              argument: nil,
              capabilities: ["preferences.read", "feedback.toast", "clipboard.write", "navigation.close"]),
        .init(slug: "lorem-ipsum",
              revision: "6fa104a181b1d68d1b012a363eb5c8f7cfa92409",
              apiVersion: "2.12.1",
              commandID: "extension:raycast:AntonNiklasson/lorem-ipsum/paragraphs",
              argument: "numberOfParagraphs",
              capabilities: ["preferences.read", "feedback.toast", "clipboard.write", "navigation.close"]),
        .init(slug: "lorem-ipsum",
              revision: "6fa104a181b1d68d1b012a363eb5c8f7cfa92409",
              apiVersion: "2.12.1",
              commandID: "extension:raycast:AntonNiklasson/lorem-ipsum/sentences",
              argument: "numberOfSentences",
              capabilities: ["preferences.read", "feedback.toast", "clipboard.write", "navigation.close"]),
        .init(slug: "lorem-ipsum",
              revision: "6fa104a181b1d68d1b012a363eb5c8f7cfa92409",
              apiVersion: "2.12.1",
              commandID: "extension:raycast:AntonNiklasson/lorem-ipsum/words",
              argument: "numberOfWords",
              capabilities: ["preferences.read", "feedback.toast", "clipboard.write", "navigation.close"]),
        .init(mode: .menuBar,
              slug: "work-time-countdown",
              revision: "72ab63313b0e2f0afbeb8eae9a6b48435583037e",
              apiVersion: "1.43.2",
              commandID: "extension:raycast:thomas/work-time-countdown/index",
              argument: nil,
              capabilities: ["view.render", "preferences.read", "preferences.open", "command.metadata"]),
        .init(mode: .view, slug: "chmod-lookup",
              revision: "d1e3f6e498147698d981c6a1d5be848b80a6c744",
              apiVersion: "1.104.24",
              commandID: "extension:raycast:taha_harradi/chmod-lookup/chmod",
              argument: "input",
              capabilities: ["view.render", "clipboard.write"])
    ] + MacOSReviewedIdentifierGeneration.Command.allCases.map { command in
        .init(slug: MacOSReviewedIdentifierGeneration.slug, revision: MacOSReviewedIdentifierGeneration.revision,
              apiVersion: "1.93.2", commandID: "extension:raycast:jmaeso/uuid-generator/" + command.rawValue,
              argument: command.arguments.names.first,
              capabilities: ["preferences.read", "feedback.toast", "clipboard.write", "storage.request"],
              additionalArguments: Array(command.arguments.names.dropFirst()),
              optionalTrailingArgumentCount: 1)
    } + [
        .init(mode: .view, slug: MacOSReviewedIdentifierGeneration.slug,
              revision: MacOSReviewedIdentifierGeneration.revision,
              apiVersion: "1.93.2", commandID: MacOSReviewedIdentifierHistory.commandID,
              argument: nil, capabilities: ["view.render", "clipboard.write", "storage.request"])
    ] + MacOSReviewedUnixTimestamp.entries + MacOSReviewedBatch18.entries + MacOSReviewedBatch19.entries + MacOSReviewedChangeCase.entries + [MacOSReviewedMarkdownPlainText.entry, MacOSReviewedJSONFormat.entry, MacOSReviewedJSONFormat.clipboard, MacOSReviewedJSONFormat.selection, MacOSReviewedJSONFormat.lines, MacOSReviewedJSONFormat.form, MacOSReviewedJSONFormat.selectionPreview]

    package static let slug = entries[0].slug
    package static let revision = entries[0].revision
    package static let apiVersion = entries[0].apiVersion
    package static let commandID = entries[0].commandID
    package static let argument = entries[0].argument!

    private static let bySlug = Dictionary(grouping: entries, by: \.slug)
    private static let byCommandID = Dictionary(uniqueKeysWithValues: (entries + MacOSReviewedDeveloperExamples.entries)
        .map { ($0.commandID, $0) })

    static func commands(for source: RaycastStoreSource) -> [Entry] {
        if source == MacOSReviewedDeveloperExamples.source { return MacOSReviewedDeveloperExamples.entries }
        return bySlug[source.slug, default: []].filter { $0.revision == source.revision }
    }

    package static func entry(for source: RaycastStoreSource) -> Entry? {
        commands(for: source).first
    }

    #if KEYLANE_LOCAL_STORE_TEST
    static func trialRuntimeGrants(_ mode: RaycastExtensionManifest.Mode) -> Set<String> {
        if mode == .menuBar { return [MacOSNoViewCapabilities.toast, MacOSReviewedRaycastAssets.capability] }
        var grants: Set<String> = [MacOSNoViewCapabilities.timers, MacOSNoViewCapabilities.commandLaunch,
            MacOSNoViewCapabilities.toast, "clipboard.write", "clipboard.read", "clipboard.paste"]
        grants.insert(MacOSReviewedRaycastAssets.capability)
        if mode == .noView {
            grants.insert(MacOSReviewedRaycastAssets.supportCapability)
            grants.insert(MacOSNoViewCapabilities.closeWindow)
        }
        if mode == .view {
            grants.formUnion(["desktop.applications.read", "desktop.applications.launch", MacOSNoViewCapabilities.closeWindow])
        }
        // Form.storeValue uses the installation's bounded cache, never password or file fields.
        if mode == .view { grants.insert(MacOSReviewedRaycastCache.capability) }
        return grants
    }

    static func localGrants(for command: RaycastExtensionManifest.Command,
                            manifest: RaycastExtensionManifest) -> Set<String>? {
        guard let schema = try? RaycastStorePreferenceSchema(manifest: manifest, commandID: command.id) else { return nil }
        var grants: Set<String> = command.mode != .noView ? [MacOSReviewedViewSession.capability] : []
        // Signed at build time. Browser presentation still requires a foreground confirmation.
        grants.insert(MacOSReviewedRaycastLocalStorage.capability)
        if command.mode != .menuBar { grants.insert("oauth.authorize") }
        grants.formUnion(trialRuntimeGrants(command.mode))
        if command.mode == .view, command.id == TrialEditorRecents.command {
            grants.insert(TrialEditorRecents.capability)
        }
        guard !schema.entries.isEmpty else { return grants }
        let fields = schema.entries.map(\.field)
        guard fields.allSatisfy({ field in
            if field.type == "appPicker" { return field.defaultValue == nil || field.optionalApplicationHint != nil }
            guard ["checkbox", "dropdown", "textfield"].contains(field.type),
                  field.defaultValue.map(field.accepts) ?? true else { return false }
            if field.type == "textfield", case .string(let text)? = field.defaultValue {
                return text.utf8.count <= 1024
            }
            if field.type != "dropdown" { return true }
            guard let options = field.options, !options.isEmpty,
                  options.allSatisfy({ $0.value.utf8.count <= 1024 }),
                  Set(options.map(\.value)).count == options.count else { return false }
            return true
        }), (try? StoreGuestLaunchContext(arguments: [:], ordinaryPreferences: [:],
                                         preferenceFields: fields).validatedPreferenceFields()) != nil else { return nil }
        // Typed selections and optional manifest hints require the same grant. No file access.
        if fields.contains(where: { $0.type == "appPicker" }) {
            grants.insert(MacOSNoViewCapabilities.selectedPreferences)
        }
        grants.insert(MacOSNoViewCapabilities.preferences)
        return grants
    }

    // The launcher is positional. Optional fields must be a suffix to prevent shifting values.
    static func localTextContract(_ fields: [RaycastExtensionManifest.Field]) -> MacOSReviewedCommandArguments? {
        let names = fields.map(\.name)
        let required = fields.prefix { $0.required == true }.count
        guard fields.count <= 16, Set(names).count == names.count,
              names.allSatisfy(StoreGuestLaunchContext.validKey),
              fields.enumerated().allSatisfy({ index, field in
                  field.type == "text" && field.required == (index < required) && field.defaultValue == nil
              }) else { return nil }
        return .init(names: names, requiredCount: required)
    }
    #endif

    static func buildEntries(for source: RaycastStoreSource, apiVersion: String,
                             manifest: RaycastExtensionManifest? = nil, manifestBytes: Data? = nil) throws -> [Entry] {
        let reviewed = commands(for: source)
        #if KEYLANE_LOCAL_STORE_TEST
        if reviewed.isEmpty, let manifest {
            // A catalog source can never inherit another revision's identity or grants.
            guard MacOSBuildProfile.qualifiedRuntimeSDKVersions.contains(apiVersion),
                  bySlug[source.slug] == nil, source.slug != MacOSReviewedDeveloperExamples.slug,
                  !MacOSReviewedStoreTool.production.contains(where: { $0.source.slug == source.slug }),
                  RaycastPublicCatalog.declaresMacOS(manifest.platforms),
                  manifest.commands.allSatisfy({ byCommandID[$0.id] == nil })
            else { throw RaycastStoreArtifactSeal.Failure.recipe }
            if MacOSLocalTrialSource.reserved(slug: source.slug, manifest: manifest) {
                guard apiVersion == "2.15.1", let manifestBytes,
                      MacOSReviewedManifestIdentity.accepts(source: source, manifest: manifest, bytes: manifestBytes,
                                                           binding: MacOSLocalTrialSource.manifestIdentity)
                else { throw RaycastStoreArtifactSeal.Failure.identity }
            } else if manifest.name != source.slug {
                throw RaycastStoreArtifactSeal.Failure.recipe
            }
            let entries = manifest.commands.compactMap { command -> Entry? in
                guard !command.disabledByDefault,
                      command.mode != .menuBar || command.arguments.isEmpty,
                      let grants = localGrants(for: command, manifest: manifest),
                      let contract = localTextContract(command.arguments) else { return nil }
                let entry = Entry(mode: command.mode, slug: source.slug, revision: source.revision, apiVersion: apiVersion,
                                  commandID: command.id, argument: contract.names.first, capabilities: grants,
                                  additionalArguments: Array(contract.names.dropFirst()),
                                  optionalTrailingArgumentCount: contract.names.count - contract.requiredCount,
                                  localTextArguments: true)
                guard MacOSExtensionRunAdmission.supports(command: command, manifest: manifest,
                                                         capabilities: grants, localEntry: entry) else { return nil }
                return entry
            }
            guard !entries.isEmpty else { throw RaycastStoreInstaller.Failure.noRunnableCommands }
            return entries
        }
        #endif
        guard !reviewed.isEmpty, reviewed.allSatisfy({ $0.apiVersion == apiVersion }) else { throw RaycastStoreBuildDependencies.Failure.unsupportedRuntimeAPI(apiVersion) }
        return reviewed
    }

    package static func entry(forCommandID commandID: String) -> Entry? {
        byCommandID[commandID]
    }

    package static func entry(forSlug slug: String) -> Entry? {
        bySlug[slug]?.first
    }

    package static func supports(_ source: RaycastStoreSource) -> Bool {
        entry(for: source) != nil
    }

    /// Git tree verified against the pinned official revision at review time.
    /// Source bodies are still fetched at install time and checked against these blob IDs.
    static func snapshot(for source: RaycastStoreSource) throws -> RaycastStoreSnapshot {
        guard let entry = entry(for: source) else {
            throw RaycastStoreArtifactSeal.Failure.identity
        }
        if entry.slug == MacOSReviewedUnixTimestamp.slug {
            return try MacOSReviewedUnixTimestamp.snapshot(for: source)
        }
        if [MacOSReviewedBatch18.dice, MacOSReviewedBatch18.dates].contains(entry.slug) {
            return try MacOSReviewedBatch18.snapshot(for: source)
        }
        if entry.slug == MacOSReviewedChangeCase.slug { return try MacOSReviewedChangeCase.snapshot(for: source) }
        if entry.slug == MacOSReviewedMarkdownPlainText.slug { return try MacOSReviewedMarkdownPlainText.snapshot(for: source) }
        if entry.slug == MacOSReviewedJSONFormat.slug { return try MacOSReviewedJSONFormat.snapshot(for: source) }
        if [MacOSReviewedBatch19.base64, MacOSReviewedBatch19.slugify].contains(entry.slug) {
            return try MacOSReviewedBatch19.snapshot(for: source)
        }
        if entry.slug == "chmod-lookup" {
            let treeSHA = "b45a3a24b561b598a389a5b655fad6336526789a"
            let data = """
            {"sha":"\(treeSHA)","truncated":false,"tree":[
            {"path":".gitignore","mode":"100644","type":"blob","sha":"84fc7188f5137d9f72743561e242133d2ae0d431","size":252},
            {"path":".prettierrc","mode":"100644","type":"blob","sha":"fc0f5030683fa6196d08943646300755fce2f207","size":48},
            {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"6401afdc6e1e8cacbb7693c028803dce9567fb38","size":438},
            {"path":"README.md","mode":"100644","type":"blob","sha":"ee4ba121e13bd47e46be173fdb43ce56976b3859","size":1257},
            {"path":"assets","mode":"040000","type":"tree","sha":"a959060f1a5e083a6e0b5d10dc112a1c83e35bc9"},
            {"path":"assets/extension-icon.png","mode":"100644","type":"blob","sha":"e652b3ad855b48779490d6d7b180d7ae2fc2ee2b","size":45996},
            {"path":"eslint.config.mjs","mode":"100644","type":"blob","sha":"a17709640a97849f1daffa9723e06c7ce3bb3fee","size":148},
            {"path":"metadata","mode":"040000","type":"tree","sha":"dda8386492a0dfcd831c2a95c1da568c32830dbd"},
            {"path":"metadata/examples.png","mode":"100644","type":"blob","sha":"2d3afeb68186c6fab405a9a499cf1ca9320c6712","size":1400923},
            {"path":"metadata/flags_to_numeric.png","mode":"100644","type":"blob","sha":"26bf6ccf595a171af1392dd91a63aef7ccf409ee","size":1407662},
            {"path":"metadata/partial.png","mode":"100644","type":"blob","sha":"f7f605816fb36cf3b2656d075ac22adcdc08130c","size":1374878},
            {"path":"package-lock.json","mode":"100644","type":"blob","sha":"86b7a87c9d38d2497e64c955d6057e1bee643c17","size":94471},
            {"path":"package.json","mode":"100644","type":"blob","sha":"e50cbaf915cd0d93bd457c714d98269e4837085c","size":1551},
            {"path":"src","mode":"040000","type":"tree","sha":"5ff51a125b09385e0644e31612407bff29d9ae37"},
            {"path":"src/chmod.tsx","mode":"100644","type":"blob","sha":"af438eac4342d3088334bbdfe8769c16ff1348d9","size":4642},
            {"path":"src/permissions.ts","mode":"100644","type":"blob","sha":"1f528b2d6526540a68a7d2c5166fca2299e5aae5","size":8043},
            {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"d33dd46c4812d02483f2ac2e7969afc30c10f355","size":409}
            ]}
            """
            return try RaycastStoreSnapshot(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(data.utf8))
        }
        if entry.slug == "work-time-countdown" {
            let treeSHA = "7210122d7ed759f871c0a725067047c7253db7ff"
            let data = """
            {"sha":"\(treeSHA)","truncated":false,"tree":[
            {"path":".eslintrc.json","mode":"100644","type":"blob","sha":"31608d807433656b86c93a9a7e15a4435e4863e8","size":240},
            {"path":".gitignore","mode":"100644","type":"blob","sha":"9ff34e3e9f383183f064267ad8d6fcd19f75e99e","size":230},
            {"path":".prettierrc","mode":"100644","type":"blob","sha":"b7d51e04aa8d3cd8c5ae5c1c1d701bfee1e6c361","size":47},
            {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"ab043e4f54063ea4d00f2e02aa354416f6645e9d","size":722},
            {"path":"README.md","mode":"100644","type":"blob","sha":"593a89c7cb362bd7e4de525d6238428f11c6c4c1","size":351},
            {"path":"assets","mode":"040000","type":"tree","sha":"8bc82394e3fb3065203c1f796783276eb9fca292"},
            {"path":"assets/icon.png","mode":"100644","type":"blob","sha":"21d05eb6d45f9b5dbe7524893567c77bd3ec080e","size":79400},
            {"path":"metadata","mode":"040000","type":"tree","sha":"2b2dd4621954798f2b6a44a90567d8dd2f0195b0"},
            {"path":"metadata/work-time-countdown-1.jpg","mode":"100644","type":"blob","sha":"156cbc501a5223d8b0362082423dbe04466651d6","size":81851},
            {"path":"package-lock.json","mode":"100644","type":"blob","sha":"60ec2136c38e50229ee314787b327dba8988646a","size":128999},
            {"path":"package.json","mode":"100644","type":"blob","sha":"f500c791de9331ce5dcb1fc1580320615abb19b2","size":4187},
            {"path":"src","mode":"040000","type":"tree","sha":"7867e16dded8b278f8bf0bf4e144daadccfc73a3"},
            {"path":"src/index.tsx","mode":"100644","type":"blob","sha":"f98e0736c4a4055ebb65626e42072458a0ea2f96","size":1024},
            {"path":"src/utils","mode":"040000","type":"tree","sha":"f6f865460fba83b48ebf6ed37727727faf16de72"},
            {"path":"src/utils/time.ts","mode":"100644","type":"blob","sha":"dd33d163efebc90e00970e555d124ab73e3df1a1","size":2437},
            {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"3546500fbbb777cb2d8d29817b842c4d85001d18","size":413}
            ]}
            """
            return try RaycastStoreSnapshot(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(data.utf8))
        }
        if entry.slug == "lorem-ipsum" {
            let treeSHA = "221b62ebbf88e5f92eff9e55097757ac2fb16596"
            let data = """
            {"sha":"\(treeSHA)","truncated":false,"tree":[
            {"path":"assets","mode":"040000","type":"tree","sha":"f8a85594e21f682c4ad4fc8a5f2f0cbe19baef46"},
            {"path":"assets/icon.png","mode":"100644","type":"blob","sha":"093368f48f750b9e25a382f3934e4dc1c9eb36e0","size":18521},
            {"path":"package-lock.json","mode":"100644","type":"blob","sha":"0c1d5a65e84ecf45393fe5f140198cd4b4d13e71","size":123290},
            {"path":"package.json","mode":"100644","type":"blob","sha":"e614983775f0e27634bb1cd553850d22475448df","size":3684},
            {"path":"src","mode":"040000","type":"tree","sha":"f3310efaa4c7fd4463cd2b8e0b7d44da91a529d8"},
            {"path":"src/html.tsx","mode":"100644","type":"blob","sha":"276b8a4244190b98e84efda24d5e96c24bf0ecc3","size":330},
            {"path":"src/paragraphs.tsx","mode":"100644","type":"blob","sha":"d0f96abc9a46f370580736cae6e04916b3f19af3","size":648},
            {"path":"src/sentences.tsx","mode":"100644","type":"blob","sha":"defe7e09a7ddd3b0752492e0362c477a9f06f3a0","size":642},
            {"path":"src/words.tsx","mode":"100644","type":"blob","sha":"1214b6eee8bf7dfc9ab06e6466064840de8f68da","size":618},
            {"path":"src/markdown.tsx","mode":"100644","type":"blob","sha":"a0d39296df78296aea822dd0e4ff74be6345b0d5","size":346},
            {"path":"src/utils.tsx","mode":"100644","type":"blob","sha":"533c37d0755a8ea23ba0fd48307af3b07ff5700f","size":6744}
            ]}
            """
            return try RaycastStoreSnapshot(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(data.utf8))
        }
        if entry.slug == "silent-mention" {
            let treeSHA = "4875d9084dc7681cb50c7b7048ea480f43f96aa3"
            let data = """
            {"sha":"\(treeSHA)","truncated":false,"tree":[
            {"path":"assets","mode":"040000","type":"tree","sha":"989ccae2c80045fa76582b2e5d905a7b3ec92a02"},
            {"path":"assets/extension-icon.png","mode":"100644","type":"blob","sha":"29bbc2308d781532ed966b39635ba8268561bc5b","size":286382},
            {"path":"package-lock.json","mode":"100644","type":"blob","sha":"a2861ff445e7be1b531988e5656c56b661cad088","size":77960},
            {"path":"package.json","mode":"100644","type":"blob","sha":"5770335e4e8234b94207fab7f6623cc8e70c9a64","size":1556},
            {"path":"src","mode":"040000","type":"tree","sha":"38b558fa1fabad669cb881e12471e929b4832f47"},
            {"path":"src/copy-zero-width-space.ts","mode":"100644","type":"blob","sha":"08fcf92401c1958d9a07fcd244f5685f81eb2352","size":208},
            {"path":"src/index.ts","mode":"100644","type":"blob","sha":"b3e6a7b6eaf3ae2991649b9c275e0a453f347127","size":731}
            ]}
            """
            return try RaycastStoreSnapshot(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(data.utf8))
        }
        guard entry.slug == "uuid-generator" else { throw RaycastStoreArtifactSeal.Failure.identity }
        let treeSHA = "aad7cb32ee3544821ece7739d3e3d62046b1a303"
        let data = """
        {"sha":"\(treeSHA)","truncated":false,"tree":[
        {"path":".eslintrc.json","mode":"100644","type":"blob","sha":"58618541a63ebb66cb90ea3ae2374446b5f4aeae","size":54},
        {"path":".gitignore","mode":"100644","type":"blob","sha":"1bdecee6756eae48c878646beac8a5181d9b6c74","size":505},
        {"path":".prettierrc","mode":"100644","type":"blob","sha":"fc0f5030683fa6196d08943646300755fce2f207","size":48},
        {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"19cc6393f4c1fc22b234ce5867f351c1d19ee77a","size":1407},
        {"path":"README.md","mode":"100644","type":"blob","sha":"eb7697b928ea41e6426d7ca1c8ff1daef9cb5b05","size":709},
        {"path":"assets","mode":"040000","type":"tree","sha":"270b09085b67b8de870610f2851504d7a3ab7bd2"},
        {"path":"assets/command-icon.png","mode":"100644","type":"blob","sha":"aa34e2bfe5f5f2320234f6d374e89c9c39c81d78","size":17477},
        {"path":"package-lock.json","mode":"100644","type":"blob","sha":"6807aee7bbb4a60183416ee4a82ee86abb350c28","size":119748},
        {"path":"package.json","mode":"100644","type":"blob","sha":"07cc04c3c82f95e85fc89138a2ca31289463fd49","size":5710},
        {"path":"src","mode":"040000","type":"tree","sha":"a8017ab1040e031cd5aef62e1884e2679a41ddc1"},
        {"path":"src/formatUuid.ts","mode":"100644","type":"blob","sha":"6fa2ff2db3349297bea6b7e50b9c5ff09ecf69ed","size":1343},
        {"path":"src/generate.tsx","mode":"100644","type":"blob","sha":"6e9e7419499dbb5171926e5e6e7963287bfb3bf7","size":1906},
        {"path":"src/generateTypeID.ts","mode":"100644","type":"blob","sha":"96e4397160b8963983e6ceb597d226da3a0044e1","size":2289},
        {"path":"src/generateUlid.tsx","mode":"100644","type":"blob","sha":"30954b9df080d62b2271edb80945c0d5bda0c448","size":1957},
        {"path":"src/generateV5.tsx","mode":"100644","type":"blob","sha":"dea68434a7f6389fc3832107d6e8f990796666f5","size":2418},
        {"path":"src/generateV7.tsx","mode":"100644","type":"blob","sha":"5f02dc6739f21913ee0796e73b812ccffcf39158","size":2059},
        {"path":"src/packTypeID.ts","mode":"100644","type":"blob","sha":"26ec562ce2cd2b3d3cac2176d4e80211899e4e0f","size":2535},
        {"path":"src/parseTypeID.ts","mode":"100644","type":"blob","sha":"898f28375806cddaeee13730b72d72a06fd5ab93","size":987},
        {"path":"src/utils","mode":"040000","type":"tree","sha":"852fafcf9de962b0ba15e1a15dc3bac8bf48be59"},
        {"path":"src/utils/uuidUtils.ts","mode":"100644","type":"blob","sha":"5398f48ca726ae663b5aded1ec332edb4e8f12e6","size":548},
        {"path":"src/uuidHistory.ts","mode":"100644","type":"blob","sha":"55a0c2b0efabd7c3cc131d6357bd184c370f43a1","size":2962},
        {"path":"src/viewHistory.tsx","mode":"100644","type":"blob","sha":"485497e55477199b19c049de4570bbfad1d8e160","size":3427},
        {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"abb15806beca5a20e5408097fbaf39c6c7517129","size":409}
        ]}
        """
        return try RaycastStoreSnapshot(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(data.utf8))
    }

    /// Previously retrieved official manifest, checked again against the pinned blob.
    static func cachedManifest(for source: RaycastStoreSource) -> Data? {
        guard entry(for: source)?.slug == "lorem-ipsum" else { return nil }
        let manifest = #"""
        {
          "$schema": "https://www.raycast.com/schemas/extension.json",
          "name": "lorem-ipsum",
          "title": "Lorem Ipsum",
          "description": "Generate Lorem Ipsum placeholder text as paragraphs, sentences or words and copy it to the clipboard, or generate placeholder text with AI.",
          "icon": "icon.png",
          "author": "AntonNiklasson",
          "contributors": [
            "GastroGeek",
            "stelo",
            "enkia",
            "j3lte"
          ],
          "keywords": [
            "generator",
            "paragraphs",
            "sentences",
            "words",
            "text",
            "lorem",
            "ipsum"
          ],
          "platforms": [
            "macOS",
            "Windows"
          ],
          "categories": [
            "Data",
            "Design Tools",
            "Developer Tools",
            "Web"
          ],
          "license": "MIT",
          "commands": [
            {
              "name": "paragraphs",
              "title": "Generate Paragraphs",
              "subtitle": "Lorem Ipsum",
              "description": "Generate random paragraphs and copy them to the clipboard",
              "mode": "no-view",
              "arguments": [
                {
                  "name": "numberOfParagraphs",
                  "type": "text",
                  "required": false,
                  "placeholder": "No. of paragraphs"
                }
              ]
            },
            {
              "name": "sentences",
              "title": "Generate Sentences",
              "subtitle": "Lorem Ipsum",
              "description": "Generate random sentences and copy them to the clipboard",
              "mode": "no-view",
              "arguments": [
                {
                  "name": "numberOfSentences",
                  "type": "text",
                  "required": false,
                  "placeholder": "No. of sentences"
                }
              ]
            },
            {
              "name": "words",
              "title": "Generate Words",
              "subtitle": "Lorem Ipsum",
              "description": "Generate random words and copy them to the clipboard",
              "mode": "no-view",
              "arguments": [
                {
                  "name": "numberOfWords",
                  "type": "text",
                  "required": false,
                  "placeholder": "No. of words"
                }
              ]
            },
            {
              "name": "markdown",
              "title": "Generate Markdown",
              "subtitle": "Lorem Ipsum",
              "description": "Generate random placeholder content as a Markdown document",
              "mode": "no-view"
            },
            {
              "name": "html",
              "title": "Generate HTML",
              "subtitle": "Lorem Ipsum",
              "description": "Generate random placeholder content as an HTML document",
              "mode": "no-view"
            },
            {
              "name": "ai-generate",
              "title": "Generate with AI",
              "subtitle": "Lorem Ipsum",
              "description": "Use AI to generate some placeholder text",
              "mode": "no-view",
              "arguments": [
                {
                  "name": "topic",
                  "type": "text",
                  "required": false,
                  "placeholder": "any topic"
                }
              ]
            }
          ],
          "preferences": [
            {
              "name": "action",
              "type": "dropdown",
              "title": "Default Action",
              "description": "What you would like to happen when running the command",
              "data": [
                {
                  "value": "clipboard",
                  "title": "Copy to Clipboard"
                },
                {
                  "value": "paste",
                  "title": "Paste to Active App"
                },
                {
                  "value": "pasteAndCopy",
                  "title": "Paste and Copy to Clipboard"
                }
              ],
              "default": "clipboard",
              "required": false
            }
          ],
          "dependencies": {
            "@raycast/api": "^2.12.1",
            "lorem-ipsum": "^3.0.0"
          },
          "devDependencies": {
            "@raycast/eslint-config": "^2.2.0",
            "@types/node": "^26.6.6",
            "@types/react": "^19.3.0",
            "eslint": "^10.14.0",
            "prettier": "^3.10.1",
            "typescript": "^6.0.3"
          },
          "scripts": {
            "build": "ray build -e dist",
            "dev": "ray develop",
            "fix-lint": "ray lint --fix",
            "lint": "ray lint"
          }
        }
        """#
        return Data((manifest + "\n").utf8)
    }

    static func manifest(data: Data, files: Set<String>, source: RaycastStoreSource,
                         apiVersion: String?, sealedEntries: Set<String>? = nil,
                         allowsToolOnly: Bool = false) throws -> RaycastExtensionManifest {
        guard let apiVersion else { return try .readStoreManifest(data, files: files, allowsToolOnly: allowsToolOnly) }
        if allowsToolOnly, MacOSReviewedStoreTool.reviewedSDK(for: source) == apiVersion {
            // This review admits Tools only. The upstream Launcher view remains browse-only.
            guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw RaycastStoreArtifactSeal.Failure.command
            }
            object["commands"] = []
            return try .readStoreManifest(JSONSerialization.data(withJSONObject: object), files: files, allowsToolOnly: true)
        }
        #if KEYLANE_LOCAL_STORE_TEST
        if commands(for: source).isEmpty {
            guard !allowsToolOnly else { throw RaycastStoreArtifactSeal.Failure.recipe }
            let parsed = try RaycastExtensionManifest.readStoreManifest(data, files: files)
            let entries = try buildEntries(for: source, apiVersion: apiVersion, manifest: parsed, manifestBytes: data)
            let ids = Set(entries.map(\.commandID))
            return try parsed.selectingStoreEntries(Set(parsed.commands.filter { ids.contains($0.id) }.map(\.entry)))
        }
        #endif
        let reviewed = try buildEntries(for: source, apiVersion: apiVersion)
        guard let entry = reviewed.first,
              var object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let commands = object["commands"] as? [[String: Any]] else {
            throw RaycastStoreArtifactSeal.Failure.recipe
        }
        if source == MacOSReviewedDeveloperExamples.source, data != MacOSReviewedDeveloperExamples.manifest {
            throw RaycastStoreArtifactSeal.Failure.integrity
        }
        var preferences = object["preferences"] as? [[String: Any]] ?? []
        var reviewedIDs = Set(reviewed.map(\.commandID))
        if (entry.slug == "lorem-ipsum" && sealedEntries == ["src/markdown.tsx"]) ||
            (entry.slug == "uuid-generator" && sealedEntries == ["src/formatUuid.ts"]) ||
            (entry.slug == "silent-mention" && sealedEntries == ["src/copy-zero-width-space.ts"]) {
            reviewedIDs = [entry.commandID]
        }
        let reviewedNames = Set(reviewedIDs.compactMap { $0.split(separator: "/").last.map(String.init) })
        var selectedCommands = commands.filter { ($0["name"] as? String).map(reviewedNames.contains) == true }
        if entry.slug == MacOSReviewedBatch18.dice {
            guard try MacOSReviewedBatch18.snapshot(for: source).files.first(where: { $0.path == "package.json" })?.verifies(data) == true
            else { throw RaycastStoreArtifactSeal.Failure.integrity }
        }
        if entry.slug == MacOSReviewedChangeCase.slug {
            guard try MacOSReviewedChangeCase.snapshot(for: source).files.first(where: { $0.path == "package.json" })?.verifies(data) == true
            else { throw RaycastStoreArtifactSeal.Failure.integrity }
        }
        if entry.slug == MacOSReviewedMarkdownPlainText.slug {
            guard try MacOSReviewedMarkdownPlainText.snapshot(for: source).files.first(where: { $0.path == "package.json" })?.verifies(data) == true
            else { throw RaycastStoreArtifactSeal.Failure.integrity }
        }
        if entry.slug == MacOSReviewedJSONFormat.slug {
            guard try MacOSReviewedJSONFormat.snapshot(for: source).files.first(where: { $0.path == "package.json" })?.verifies(data) == true
            else { throw RaycastStoreArtifactSeal.Failure.integrity }
            // The string form keeps its previous empty schema. Only the transforms
            // receive indentation and opt-in paste settings.
            let transformPreferences = preferences.filter {
                guard let name = $0["name"] as? String else { return false }
                return ["indent", "autopaste"].contains(name)
            }
            for index in selectedCommands.indices {
                switch selectedCommands[index]["name"] as? String {
                case "formatClipboard", "formatSelection", "index":
                    selectedCommands[index]["preferences"] = transformPreferences
                case "formatJsonLines":
                    selectedCommands[index]["preferences"] = transformPreferences.filter { $0["name"] as? String == "autopaste" }
                case "formatSelectionAndShow":
                    selectedCommands[index]["preferences"] = transformPreferences.filter { $0["name"] as? String == "indent" }
                default: break
                }
            }
            preferences.removeAll()
        }
        if entry.slug == MacOSReviewedBatch19.base64 {
            guard try MacOSReviewedBatch19.snapshot(for: source).files.first(where: { $0.path == "package.json" })?.verifies(data) == true
            else { throw RaycastStoreArtifactSeal.Failure.integrity }
            // Only the excluded interactive view uses this preference.
            preferences.removeAll { $0["name"] as? String == "defaultAction" }
        }
        if entry.slug == "uuid-generator" {
            for index in preferences.indices where preferences[index]["name"] as? String == "defaultAction" {
                let options = preferences[index]["data"] as? [[String: Any]]
                preferences[index]["data"] = options?.filter { $0["value"] as? String == "copy" }
            }
        }
        if entry.slug == "lorem-ipsum" {
            for index in preferences.indices where preferences[index]["name"] as? String == "action" {
                let options = preferences[index]["data"] as? [[String: Any]]
                preferences[index]["data"] = options?.filter { $0["value"] as? String == "clipboard" }
            }
        }
        object["commands"] = selectedCommands
        object["preferences"] = preferences
        let verified = try RaycastExtensionManifest.readStoreManifest(JSONSerialization.data(withJSONObject: object), files: files)
        let reviewedByID = Dictionary(uniqueKeysWithValues: reviewed.map { ($0.commandID, $0) })
        guard Set(verified.commands.map(\.id)) == reviewedIDs,
              verified.commands.allSatisfy({ command in
                  guard let review = reviewedByID[command.id], review.mode == command.mode else { return false }
                  if review.slug == MacOSReviewedChangeCase.slug { return MacOSReviewedChangeCase.supports(command) }
                  if review.commandID == MacOSReviewedCustomDice.commandID { return MacOSReviewedCustomDice.supports(command) }
                  if let generator = MacOSReviewedIdentifierGeneration.command(command.id) {
                      let contract = generator.arguments
                      return command.arguments.map(\.name) == contract.names &&
                          command.arguments.enumerated().allSatisfy {
                              $0.element.type == "text" && $0.element.required == ($0.offset < contract.requiredCount)
                          }
                  }
                  if !review.argumentChoices.isEmpty {
                      guard command.arguments.count == 1, let argument = command.arguments.first,
                            argument.name == review.argument, argument.type == "dropdown",
                            argument.required == !review.argumentIsOptional,
                            let options = argument.options, options.count == review.argumentChoices.count
                      else { return false }
                      return Set(options.map(\.value)) == Set(review.argumentChoices.map(\.value))
                  }
                  if review.mode == .view {
                      return review.argumentNames.isEmpty ? command.arguments.isEmpty : review.permitsViewArguments(command.arguments)
                  }
                  return true
              }) else {
            throw RaycastStoreArtifactSeal.Failure.command
        }
        return verified
    }
}
