import Foundation

enum MacOSReviewedBatch18 {
    static let revision = "a35d16d7452ec42feaa1a1b7a62ba0fbceaf8ed6"
    static let dice = "dice-and-coin"
    static let dates = "random-date-generator"
    static let dateCommandID = "extension:raycast:yasinozmeen/random-date-generator/generate"
    private static let sdk = "1.104.25"

    static let entries: [MacOSReviewedRaycastCommand.Entry] =
        ["toss-coin", "throw-dice"].map { command in
            .init(slug: dice, revision: revision, apiVersion: sdk,
                  commandID: "extension:raycast:yonbergman/dice-and-coin/" + command, argument: nil,
                  capabilities: [MacOSNoViewCapabilities.toast, MacOSNoViewCapabilities.liveToast,
                                 MacOSNoViewCapabilities.timers])
        } + [
            MacOSReviewedCustomDice.entry,
            .init(mode: .view, slug: dates, revision: revision, apiVersion: sdk,
                  commandID: dateCommandID, argument: nil,
                  capabilities: [MacOSReviewedViewSession.capability, MacOSNoViewCapabilities.preferences,
                                 MacOSNoViewCapabilities.clipboard, MacOSNoViewCapabilities.openPreferences])
        ]

    static func permitsPreference(_ entry: RaycastStorePreferenceSchema.Entry, commandID: String) -> Bool {
        guard commandID == dateCommandID, entry.id.scope == .extensionWide else { return false }
        switch (entry.id.name, entry.field.type) {
        case ("startDate", "textfield"), ("endDate", "textfield"), ("dateFormat", "dropdown"): return true
        default: return false
        }
    }

    static func snapshot(for source: RaycastStoreSource) throws -> RaycastStoreSnapshot {
        guard source.revision == revision else { throw RaycastStoreArtifactSeal.Failure.identity }
        let treeSHA: String
        let body: String
        switch source.slug {
        case "dice-and-coin":
            treeSHA = "cd9c5c3151b97955427915afc5a2e1e25df3cfcc"
            body = """
            {"sha":"\(treeSHA)","truncated":false,"tree":[
            {"path":".gitignore","mode":"100644","type":"blob","sha":"ec47e1f86b7d99657c5193f32ca9731e67dc8b00","size":506},
            {"path":".prettierrc","mode":"100644","type":"blob","sha":"fc0f5030683fa6196d08943646300755fce2f207","size":48},
            {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"6183546106a511ff63670109f9eebcf1575c508c","size":262},
            {"path":"README.md","mode":"100644","type":"blob","sha":"dd90e89e9f87b5b5ad8141fc9ebd02d2baaefd90","size":170},
            {"path":"assets","mode":"040000","type":"tree","sha":"9ea71cee7614277698acab9edee9ba8c003ad451"},
            {"path":"assets/dice.png","mode":"100644","type":"blob","sha":"0ca8d0b1d31c7fa98bb13f2de838d86bc8dcc282","size":118363},
            {"path":"assets/toss.png","mode":"100644","type":"blob","sha":"dbab19eae2ca3e3fc72cef5d018734390feafd39","size":177922},
            {"path":"eslint.config.js","mode":"100644","type":"blob","sha":"50f86489f3b2d929d43469860699ca4ca5f86709","size":165},
            {"path":"metadata","mode":"040000","type":"tree","sha":"23f6c15559a13df6604ab14839d36a6e72dbf353"},
            {"path":"metadata/screenshot-01.png","mode":"100644","type":"blob","sha":"835bd6ca870193d63c18aad2c79322ee3b04963f","size":1264696},
            {"path":"metadata/screenshot-02.png","mode":"100644","type":"blob","sha":"eadede8d569c2cb6777c504161321062be46fabc","size":1258621},
            {"path":"metadata/screenshot-03.png","mode":"100644","type":"blob","sha":"168382e9ca256f50c618a7d9537bd2cc80794a3c","size":1259528},
            {"path":"package-lock.json","mode":"100644","type":"blob","sha":"57f1bba71cc2391d792ed2efd39889a76cbd31dd","size":105580},
            {"path":"package.json","mode":"100644","type":"blob","sha":"e7d691419e46fa5d4c1fab6579e173a5a861f0b7","size":2365},
            {"path":"src","mode":"040000","type":"tree","sha":"f90b2863951b648901e518feff5e37c8b87434e4"},
            {"path":"src/throw-custom-dice.tsx","mode":"100644","type":"blob","sha":"02ef91d1d297573dca07f7ca574e511fdad0c8c6","size":1302},
            {"path":"src/throw-dice.tsx","mode":"100644","type":"blob","sha":"1d63b38809561191ff73cd43a724b2050507855c","size":443},
            {"path":"src/toss-coin.tsx","mode":"100644","type":"blob","sha":"dff3fd023549acbb4047aa22d7b611bf362b2931","size":440},
            {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"d33dd46c4812d02483f2ac2e7969afc30c10f355","size":409}
            ]}
            """
        case "random-date-generator":
            treeSHA = "074083e74738b0d8f73228b1fd8b82e8deb5ebc7"
            body = """
            {"sha":"\(treeSHA)","truncated":false,"tree":[
            {"path":".gitignore","mode":"100644","type":"blob","sha":"84fc7188f5137d9f72743561e242133d2ae0d431","size":252},
            {"path":".prettierrc","mode":"100644","type":"blob","sha":"fc0f5030683fa6196d08943646300755fce2f207","size":48},
            {"path":"CHANGELOG.md","mode":"100644","type":"blob","sha":"e5f671511f984576938948274690d81816c6cca3","size":270},
            {"path":"README.md","mode":"100644","type":"blob","sha":"b7ae184e8e4fdffccd3ef0b5dd1d96a61f0eac57","size":1038},
            {"path":"assets","mode":"040000","type":"tree","sha":"d5bb9fa23c1e518393fe3e18be2c32f1cb97203e"},
            {"path":"assets/icon.png","mode":"100644","type":"blob","sha":"5bec9555d444e62eecc69fc7792ce2031b0c70d6","size":25780},
            {"path":"eslint.config.js","mode":"100644","type":"blob","sha":"50f86489f3b2d929d43469860699ca4ca5f86709","size":165},
            {"path":"metadata","mode":"040000","type":"tree","sha":"2f34d8c69380b1a39f87894eb5484e53b72ee29d"},
            {"path":"metadata/random-date-generator-1.png","mode":"100644","type":"blob","sha":"54f47fff65b61f4f13a9b2b4853df8c354c89355","size":1082182},
            {"path":"package-lock.json","mode":"100644","type":"blob","sha":"9bd59ff8bd486bc1f0ad28db93203aa4b0a06288","size":105747},
            {"path":"package.json","mode":"100644","type":"blob","sha":"66583f7599e2741bdd6a5df3423a59d4da2d5e44","size":2695},
            {"path":"src","mode":"040000","type":"tree","sha":"a0d011efc775fc11b0caaead05241213d2c91738"},
            {"path":"src/generate.tsx","mode":"100644","type":"blob","sha":"79af321fc4a4d58e5c63978a43d0dbd02b22925b","size":3075},
            {"path":"tsconfig.json","mode":"100644","type":"blob","sha":"abb15806beca5a20e5408097fbaf39c6c7517129","size":409}
            ]}
            """
        default: throw RaycastStoreArtifactSeal.Failure.identity
        }
        return try RaycastStoreSnapshot(source: source, treeSHA: treeSHA, recursiveTreeJSON: Data(body.utf8))
    }
}
