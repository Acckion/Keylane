import CryptoKit
import Darwin
import Foundation
import Network
import os
@testable import KeylaneCore

@main enum DriverHost {
    @MainActor static func main() async {
        guard CommandLine.arguments.count == 3 else { exit(64) }
        let mode = CommandLine.arguments[1]
        let scratch = URL(fileURLWithPath: CommandLine.arguments[2])
        if mode == "reviewed-adapter" {
            do {
                for file in MacOSReviewedRaycastAPI.files + MacOSReviewedRaycastAssets.files {
                    let path = scratch.appendingPathComponent(file.path)
                    try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try file.body.write(to: path, options: .withoutOverwriting)
                }
                exit(0)
            } catch { exit(1) }
        }
        if mode == "reviewed-view-adapter" {
            do {
                for file in MacOSReviewedRaycastViewAdapter.files + MacOSReviewedRaycastAssets.files {
                    let path = scratch.appendingPathComponent(file.path)
                    try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try file.body.write(to: path, options: .withoutOverwriting)
                }
                for name in ["Batch03NativeView", "Batch03LegacyRender", "Batch03ViewEffects", "Batch04DataHooks", "Batch04DataAccess", "Batch04HTTPMethods", "Batch04HTTPAuth", "Batch04Stream", "Batch04SelectedSQLite", "Batch05List", "Batch05Chmod", "Batch05DropdownStorage", "Batch06GridForm", "Batch06FormState", "Batch07Menu", "Batch07Countdown", "Batch08Desktop", "Batch09Windows", "Batch10AIAsk", "Batch10UseAI", "Batch11UseExec"] {
                    try MacOSReviewedRaycastViewAdapter.wrapper(command: name + ".tsx")
                        .write(to: scratch.appendingPathComponent(name + "Entry.mjs"), options: .withoutOverwriting)
                }
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        let ownership: MacOSStoreOwnership?
        if mode == "owner-loss" {
            let path = scratch.appendingPathComponent("owner.lock")
            var info = stat()
            guard lstat(path.path, &info) == 0,
                  let lock = try? MacOSStoreOwnership(path: path, device: Int64(info.st_dev), inode: info.st_ino,
                                                      exclusive: true) else { exit(65) }
            ownership = lock
        } else {
            ownership = nil
        }
        let observed = ObservedEffects()
        let dataProbe = FixtureDataHTTP()
        let network = mode.hasPrefix("view-production-b04-data-") || mode.hasPrefix("view-production-b04-write-") || mode.hasPrefix("view-production-b04-auth-") || mode.hasPrefix("view-production-b04-stream-") || mode.hasPrefix("view-production-b05-") || mode.hasPrefix("view-production-b07-") || mode.hasPrefix("launcher-restart-") ? dataProbe.transport() : nil
        let driver = MacOSRestrictedNoViewDriver(application: .main, expectedDigest: mode == "helper-digest" ? "" : FixtureSigning.digest,
                                                 signingRequirement: FixtureSigning.requirement, ownership: ownership,
                                                 deliver: { observed.record($0) },
                                                 storage: mode.hasPrefix("batch-02-") || mode.hasPrefix("view-production-b04-")
                                                    || mode.hasPrefix("batch-04-cache-") || mode.hasPrefix("view-production-b04-auth-") || mode.hasPrefix("view-production-b05-persist") || mode.hasPrefix("view-production-b06-form-state") || mode.hasPrefix("launcher-restart-") ? .init(root: scratch) : nil,
                                                 network: network)
        if mode == "launcher-restart-cleanup" {
            for sample in RestartSample.allCases {
                let suite = restartSuite(sample, scratch: scratch)
                UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            }
            exit(0)
        }
        if mode == "launcher-restart-seed" || mode == "launcher-restart-open" {
            do {
                try await exerciseLauncherRestart(seed: mode.hasSuffix("-seed"), driver: driver, scratch: scratch)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("Launcher restart: \(error)\n".utf8))
                exit(1)
            }
        }
        #if BATCH_10_ASK_FIXTURE
        if mode == "batch-11-use-exec" {
            do { try await Batch11UseExecFixture.run(driver: driver, scratch: scratch); exit(0) }
            catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode.hasPrefix("batch-10-use-ai-") {
            do { try await Batch10UseAIFixture.run(String(mode.dropFirst("batch-10-use-ai-".count)), driver: driver, scratch: scratch); exit(0) }
            catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode.hasPrefix("batch-10-ask-") {
            do { try await Batch10AIAskFixture.run(String(mode.dropFirst("batch-10-ask-".count)), driver: driver, scratch: scratch); exit(0) }
            catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        #endif
        #if BATCH_10_FIXTURE
        if mode.hasPrefix("batch-10-") {
            do { try await Batch10ToolFixture.run(String(mode.dropFirst("batch-10-".count)), driver: driver); exit(0) }
            catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        #endif
        if mode.hasPrefix("batch-09-no-view-") {
            do {
                let scenario = String(mode.dropFirst("batch-09-no-view-".count))
                let bytes = try Data(contentsOf: scratch.appendingPathComponent("Batch09NoView.js"))
                let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
                let receipt = StoreRuntimeBridge.Receipt(provenance: .init(installation: installation,
                    entry: "src/main.js", projectDigest: "", runtimeDigest: ""), artifactDigest: MacOSExtensionBuild.hash(bytes))
                let lease = OSAllocatedUnfairLock(initialState: true)
                var launch = StoreGuestLaunchContext(arguments: ["mode": scenario])
                launch.invocation = .init(type: scenario == "background" ? .background : .userInitiated)
                let grants: Set<String>
                switch scenario {
                case "browser-all-grants":
                    grants = MacOSReviewedDesktopAction.Interaction.noViewCapabilities
                    guard grants.count > 11 else { throw CocoaError(.fileReadUnknown) }
                case "browser-allowed", "browser-revoked", "browser-no-connection":
                    grants = [MacOSReviewedBrowserSession.tabsCapability, MacOSReviewedBrowserSession.contentCapability]
                case "browser-denied": grants = ["desktop.applications.read"]
                case "no-window", "write-denied": grants = ["desktop.windows.active.read"]
                case "write-allowed", "write-stale": grants = ["desktop.windows.active.read", "desktop.windows.write"]
                case "denied": grants = ["desktop.applications.read"]
                case "background": grants = ["desktop.windows.active.read", "desktop.windows.visible.read", "desktop.windows.write"]
                default: grants = ["desktop.windows.active.read", "desktop.windows.visible.read"]
                }
                let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
                    commandID: "extension:raycast:fixture/windows/run", capabilities: grants,
                    launchContext: launch, macOSLease: lease, liveLease: { lease.withLock { $0 } })
                let browserURL = URL(string: "https://fixture.example/hidden?token=synthetic")!
                let browserDoc = MacOSReviewedBrowserSession.Document(connection: UUID(), generation: UUID(), url: browserURL)!
                let browser = MacOSReviewedBrowserSession(source: scenario == "browser-no-connection" ? nil : { _, body in
                    .init(document: browserDoc, text: body ? "Synthetic page" : nil)
                })
                await browser.approve(browserDoc)
                var calls = 0
                let desktop: MacOSNoViewCapabilities.Desktop = { action, current in
                    calls += 1
                    if scenario.hasPrefix("browser-") {
                        switch action {
                        case .browserTabs: return await browser.tabs(authorized: current)
                        case .browserText(let options):
                            if scenario == "browser-revoked" { await browser.revoke() }
                            return await browser.text(options, authorized: current)
                        default: return nil
                        }
                    }
                    guard current(), scenario == "allowed" || scenario.hasPrefix("write-") else { return nil }
                    switch action {
                    case .query(let query, nil): return windowFixture(query, writable: scenario.hasPrefix("write-"))
                    case .setWindowBounds(let change):
                        guard scenario == "write-allowed", change.id.uuidString == "00000000-0000-0000-0000-000000000001" else { return nil }
                        switch (calls, change.bounds) {
                        case (2, .geometry(let bounds)):
                            let display = CGRect(x: -200, y: 0, width: 1000, height: 800)
                            let before = CGRect(x: -40, y: 20, width: 600, height: 400)
                            guard bounds.applying(to: before, displays: [display]) == CGRect(x: -60, y: 20, width: 600, height: 400) else { return nil }
                        case (3, .fullscreen): break
                        default: return nil
                        }
                        return Data("{}".utf8)
                    default: return nil
                    }
                }
                try await MacOSNoViewCapabilities.$desktop.withValue(desktop) {
                    try await driver.run(bytes: bytes, ticket: ticket)
                }
                let expected = ["allowed": 2, "no-window": 1, "write-allowed": 3, "write-denied": 1, "write-stale": 2,
                                "browser-allowed": 2, "browser-all-grants": 2, "browser-revoked": 2, "browser-no-connection": 2]
                exit(calls == expected[scenario, default: 0] ? 0 : 1)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode.hasPrefix("batch-08-no-view-") {
            do {
                let scenario = String(mode.dropFirst("batch-08-no-view-".count))
                let bytes = try Data(contentsOf: scratch.appendingPathComponent("Batch08NoView.js"))
                let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
                let receipt = StoreRuntimeBridge.Receipt(provenance: .init(installation: installation,
                    entry: "src/main.js", projectDigest: "", runtimeDigest: ""), artifactDigest: MacOSExtensionBuild.hash(bytes))
                let lease = OSAllocatedUnfairLock(initialState: true)
                var launch = StoreGuestLaunchContext(arguments: ["mode": scenario])
                launch.invocation = .init(type: scenario == "background" ? .background : .userInitiated)
                let grants: Set<String> = scenario == "denied" ? [] : ["desktop.finder.selection", "desktop.applications.read", "clipboard.read",
                    "files.selection.open", "desktop.web.open", "clipboard.paste", "clipboard.history.read", "files.selection.trash"]
                let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
                    commandID: "extension:raycast:fixture/desktop/run", capabilities: grants,
                    launchContext: launch, macOSLease: lease, liveLease: { lease.withLock { $0 } })
                let token = "/selection/00000000-0000-0000-0000-000000000001"
                var calls = 0
                let desktop: MacOSNoViewCapabilities.Desktop = { action, current in
                    calls += 1
                    try? await Task.sleep(for: .milliseconds(25))
                    guard current() else { return nil }
                    switch action {
                    case .query(.selectedFinderItems, nil):
                        return try? JSONEncoder().encode([["path": token]])
                    case .query(.applications, let target) where target == token:
                        return Data(#"[{"name":"Editor","bundleId":"fixture.editor"}]"#.utf8)
                    case .query(.clipboard, nil):
                        return Data(#"{"text":"synthetic"}"#.utf8)
                    case .clipboardHistory(1):
                        return Data(#"{"text":"prior fixture"}"#.utf8)
                    case .trash(let tokens) where tokens == [token]:
                        return Data(#"{"status":"success","moved":"1"}"#.utf8)
                    case .operation(let action) where action.kind == .open && action.target == token && action.application == "fixture.editor":
                        return Data("{}".utf8)
                    case .operation(let action) where action.kind == .paste && action.text == "fixture" && scenario == "allowed":
                        return Data("{}".utf8)
                    case .operation(let action) where [.preview, .openWith].contains(action.kind) && action.target == token:
                        if scenario == "file-ui-revoked" {
                            lease.withLock { $0 = false }
                            return nil
                        }
                        return scenario == "file-ui-accepted" ? Data("{}".utf8) : nil
                    default: return nil
                    }
                }
                do {
                    try await MacOSNoViewCapabilities.$desktop.withValue(desktop) {
                        try await driver.run(bytes: bytes, ticket: ticket)
                    }
                } catch where scenario == "file-ui-revoked" && calls == 2 && !lease.withLock({ $0 }) { exit(0) }
                let expected = if scenario == "background" || scenario == "denied" { 0 }
                    else if scenario == "file-ui-revoked" { -1 }
                    else if scenario.hasPrefix("file-ui-") { 3 }
                    else { 7 }
                exit(calls == expected ? 0 : 1)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode.hasPrefix("batch-07-no-view-") {
            do {
                let denied = mode.hasSuffix("denied")
                let isBackground = mode.hasSuffix("background")
                let bytes = try Data(contentsOf: scratch.appendingPathComponent("Batch07Lifecycle.js"))
                let installation = StoreRuntimeBridge.Installation(id: UUID().uuidString, generation: 1)
                let receipt = StoreRuntimeBridge.Receipt(provenance: .init(installation: installation,
                    entry: "src/main.js", projectDigest: "", runtimeDigest: ""), artifactDigest: MacOSExtensionBuild.hash(bytes))
                let lease = OSAllocatedUnfairLock(initialState: true)
                let commandID = "extension:raycast:fixture/lifecycle/source"
                var launch = StoreGuestLaunchContext()
                launch.invocation = .init(type: isBackground ? .background : .userInitiated, context: #"{"scope":"fixture"}"#,
                                          fallbackText: "中文")
                launch.destinations = denied ? [] : ["extension:raycast:fixture/lifecycle/target"]
                let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: installation, receipt: receipt,
                    commandID: commandID, capabilities: MacOSNoViewCapabilities.lifecycle,
                    launchContext: launch, macOSLease: lease, liveLease: { lease.withLock { $0 } })
                do {
                    try await driver.run(bytes: bytes, ticket: ticket)
                } catch MacOSRestrictedNoViewDriver.Failure.rejected where denied && observed.history.isEmpty { exit(0) }
                guard !denied, observed.history == (isBackground ? ["metadata:background"] : ["metadata:userInitiated", "launch:target"]),
                      isBackground || observed.launches.first?.input == .init(type: .background, context: #"{"result":"test"}"#,
                                                                    fallbackText: "fallback", forwarded: true) else { exit(1) }
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8)); exit(1)
            }
        }
        if mode.hasPrefix("batch-04-sqlite-") {
            do {
                let allowed = mode.hasSuffix("allowed")
                let bytes = try Data(contentsOf: scratch.appendingPathComponent("Batch04SQLite.js"))
                let id = UUID().uuidString
                let lease = OSAllocatedUnfairLock(initialState: true)
                let receipt = StoreRuntimeBridge.Receipt(
                    provenance: .init(installation: .init(id: id, generation: 0),
                                      entry: "src/main.js", projectDigest: "", runtimeDigest: ""),
                    artifactDigest: MacOSExtensionBuild.hash(bytes))
                var launch = StoreGuestLaunchContext(arguments: ["mode": allowed ? "allowed" : "denied"])
                launch.packagedAssets = ["/assets/sample.sqlite": try Data(contentsOf: scratch.appendingPathComponent("batch-04-fixture.sqlite"))]
                let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(),
                    installation: .init(id: id, generation: 1), receipt: receipt,
                    commandID: "extension:raycast:fixture/batch-04/sql",
                    capabilities: allowed ? [MacOSReviewedRaycastAssets.capability, MacOSNoViewCapabilities.sqlite]
                        : [MacOSReviewedRaycastAssets.capability],
                    launchContext: launch, macOSLease: lease, liveLease: { lease.withLock { $0 } })
                try await driver.run(bytes: bytes, ticket: ticket)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode.hasPrefix("batch-04-cache-") {
            do {
                let phase = String(mode.dropFirst("batch-04-cache-".count))
                let bytes = try Data(contentsOf: scratch.appendingPathComponent("Batch04Cache.js"))
                let installation = "00000000-0000-4000-8000-000000000004"
                let lease = OSAllocatedUnfairLock(initialState: true)
                let receipt = StoreRuntimeBridge.Receipt(
                    provenance: .init(installation: .init(id: installation, generation: 0),
                                      entry: "src/main.js", projectDigest: "", runtimeDigest: ""),
                    artifactDigest: MacOSExtensionBuild.hash(bytes))
                let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(),
                    installation: .init(id: installation, generation: 1), receipt: receipt,
                    commandID: "extension:raycast:fixture/batch-04/main",
                    capabilities: phase == "denied" ? [] : [MacOSReviewedRaycastCache.capability],
                    launchContext: .init(arguments: ["mode": phase]), macOSLease: lease, liveLease: { lease.withLock { $0 } })
                try await driver.run(bytes: bytes, ticket: ticket)
                exit(observed.history.isEmpty ? 0 : 1)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode.hasPrefix("batch-03-hud-") {
            do {
                let allowed = mode == "batch-03-hud-allowed"
                try await exerciseHUD(driver, scratch: scratch, navigation: allowed)
                exit(observed.history == (allowed ? ["close:true:suspended", "Scoped HUD"] : []) ? 0 : 1)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode.hasPrefix("view-production-") {
            do {
                try await runThroughRegistry(driver: driver, scratch: scratch, withCapabilities: false, viewMode: mode)
                if mode == "view-production-b04-data-allowed" {
                    let trace = await dataProbe.events()
                    guard trace.contains("aborted:/old"), trace.contains("request:/new"), trace.contains("request:/favicon.ico"),
                          !trace.contains("completed:/old") else {
                        FileHandle.standardError.write(Data(String(describing: trace).utf8))
                        exit(1)
                    }
                } else if mode == "view-production-b04-data-close" {
                    for _ in 0..<20 {
                        if await dataProbe.events().contains("aborted:/old") { break }
                        try await Task.sleep(for: .milliseconds(10))
                    }
                    let trace = await dataProbe.events()
                    guard trace == ["request:/old", "aborted:/old"] else {
                        FileHandle.standardError.write(Data(String(describing: trace).utf8))
                        exit(1)
                    }
                } else if mode == "view-production-b04-data-denied" {
                    let trace = await dataProbe.events()
                    guard trace.isEmpty else { exit(1) }
                }
                if mode == "view-production-b07-countdown" {
                    guard observed.history.first?.hasPrefix("metadata:") == true,
                          observed.history.last?.hasSuffix("/main") == true else {
                        FileHandle.standardError.write(Data(String(describing: observed.history).utf8)); exit(1)
                    }
                    exit(0)
                }
                if mode.hasPrefix("view-production-b04-write-") {
                    let events = await dataProbe.events()
                    guard events == (mode.hasSuffix("-allowed") ? ["request:/write", "completed:/write"] : []) else { exit(1) }
                }
                if mode.hasPrefix("view-production-b04-auth-") {
                    let events = await dataProbe.events()
                    guard events == (mode.hasSuffix("-allowed") ? ["request:/auth", "completed:/auth"] : []) else { exit(1) }
                }
                if mode.hasPrefix("view-production-b04-stream-") {
                    let events = await dataProbe.events()
                    guard events == (mode.hasSuffix("-allowed") ? ["stream:/large-array"] : []) else { exit(1) }
                }
                let expected = switch mode {
                case "view-production-effects": ["clear:false", "close:false:suspended", "View HUD", "root:true", "close:false"]
                case "view-production-b07-menu": ["metadata:Clicked"]
                default: [String]()
                }
                if observed.history != expected {
                    FileHandle.standardError.write(Data(String(describing: observed.history).utf8))
                    exit(1)
                }
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode == "view-session-react" || mode == "view-session-react-group-denied" {
            do {
                try exerciseReactView(scratch: scratch, helper: driver.verifiedHelper(), chooseGroup: mode.hasSuffix("group-denied"))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode.hasPrefix("view-session-feedback-") {
            do {
                try exerciseViewFeedback(mode, helper: driver.verifiedHelper())
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode.hasPrefix("view-session-") {
            do {
                try exerciseViewSession(mode, helper: driver.verifiedHelper())
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode == "batch-01-values" || mode == "batch-01-no-grants" {
            do {
                try await exerciseBatch01(driver, scratch: scratch, allow: mode == "batch-01-values")
                exit(observed.history.isEmpty ? 0 : 1)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode.hasPrefix("batch-02-files-") {
            do {
                let phase = String(mode.dropFirst("batch-02-files-".count))
                let allowed = phase != "denied"
                let bytes = try Data(contentsOf: scratch.appendingPathComponent("Batch02Assets.js"))
                let id = UUID(uuidString: "00000000-0000-4000-8000-000000000003")!
                let lease = OSAllocatedUnfairLock(initialState: true)
                let receipt = StoreRuntimeBridge.Receipt(
                    provenance: .init(installation: .init(id: id.uuidString, generation: 0),
                                      entry: "src/main.js", projectDigest: "", runtimeDigest: ""),
                    artifactDigest: MacOSExtensionBuild.hash(bytes))
                var context = StoreGuestLaunchContext(arguments: ["mode": phase])
                context.packagedAssets = try MacOSReviewedRaycastAssets.contents([
                    .init(path: "assets/sub/hello.txt", body: Data("你好".utf8)),
                    .init(path: "assets/bytes.bin", body: Data([0, 128, 255])),
                    .init(path: "package.json", body: Data("excluded".utf8)),
                ])
                let ticket = StoreGuestRunTicket(id: UUID(), profileID: id,
                    installation: .init(id: id.uuidString, generation: 1), receipt: receipt,
                    commandID: "extension:raycast:fixture/batch-02-assets/main",
                    capabilities: allowed ? [MacOSReviewedRaycastAssets.capability, MacOSReviewedRaycastAssets.supportCapability, MacOSReviewedRaycastCache.capability] : [],
                    launchContext: context, macOSLease: lease, liveLease: { lease.withLock { $0 } })
                try await driver.run(bytes: bytes, ticket: ticket)
                exit(0)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if mode.hasPrefix("batch-02-") {
            do {
                try await exerciseBatch02(driver, scratch: scratch, mode: String(mode.dropFirst("batch-02-".count)))
                let expected = mode == "batch-02-write" ? ["extension preferences", "extension:raycast:fixture/batch-02/main"] : []
                let diagnosticsMatch = mode == "batch-02-write"
                    ? observed.diagnostics.count == 2 && observed.diagnostics[0].exceptionCategory == .object
                        && observed.diagnostics[1].residentBytes != nil
                    : observed.diagnostics.isEmpty
                exit(observed.history == expected && diagnosticsMatch ? 0 : 1)
            } catch {
                FileHandle.standardError.write(Data(String(describing: error).utf8))
                exit(1)
            }
        }
        if ["live-toast", "live-toast-revoked", "live-toast-failure"].contains(mode) {
            do { try await exerciseLiveToast(mode, driver: driver, observed: observed); exit(0) }
            catch { fputs("live toast: \(error)\n", stderr); exit(72) }
        }
        if ["capabilities", "capability-denied", "capability-error", "capability-revoked",
            "default-async", "default-rejection", "default-pending"].contains(mode) {
            do { try await exerciseCapabilities(mode, driver: driver, observed: observed); exit(0) }
            catch { exit(1) }
        }
        if mode == "registry-disable" || mode == "registry-capabilities" {
            do {
                try await runThroughRegistry(driver: driver, scratch: scratch, withCapabilities: mode == "registry-capabilities")
                exit(mode == "registry-disable" || observed.history == ["sealed toast", "protected value"] ? 0 : 1)
            }
            catch { exit(1) }
        }
        let source: String
        switch mode {
        case "normal", "replay", "digest", "helper-digest":
            source = """
            if (["require", "process", "fetch", "Buffer", "setTimeout", "ObjC", "MacOSExtensionRunHelper"].some(name => name in globalThis)) {
                throw new Error("unexpected host API");
            }
            if (6 * 7 !== 42) throw new Error("bad evaluation");
            """
        case "exception": source = "throw new Error('synthetic')"
        case "cancel", "timeout", "parent-loss", "owner-loss": source = "while(true) {}"
        default: exit(64)
        }
        let bytes = Data(source.utf8), id = UUID()
        let receipt = StoreRuntimeBridge.Receipt(
            provenance: .init(installation: .init(id: id.uuidString, generation: 0),
                              entry: "src/main.js", projectDigest: "", runtimeDigest: ""),
            artifactDigest: mode == "digest" ? "" : MacOSExtensionBuild.hash(bytes)
        )
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: .init(id: id.uuidString, generation: 1),
                                         receipt: receipt, commandID: "first-party", capabilities: [], launchContext: .init(),
                                         liveLease: { true })
        do {
            if mode == "cancel" {
                let run = Task { try await driver.run(bytes: bytes, ticket: ticket) }
                let deadline = ContinuousClock.now + .seconds(4)
                while !FileManager.default.fileExists(atPath: scratch.appendingPathComponent("cancel").path),
                      ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
                run.cancel()
                do { try await run.value } catch is CancellationError { exit(0) }
                exit(1)
            }
            try await driver.run(bytes: bytes, ticket: ticket)
            if mode == "replay" {
                do { try await driver.run(bytes: bytes, ticket: ticket) }
                catch MacOSRestrictedNoViewDriver.Failure.rejected { exit(0) }
            }
            exit(mode == "normal" ? 0 : 1)
        } catch MacOSRestrictedNoViewDriver.Failure.rejected {
            exit(mode == "helper-digest" ? 0 : 1)
        } catch MacOSRestrictedNoViewDriver.Failure.invalidArtifact {
            exit(mode == "digest" ? 0 : 1)
        } catch MacOSOwnedHelperProcess.Failure.failed {
            exit(mode == "exception" || mode == "timeout" ? 0 : 1)
        } catch { exit(1) }
    }

    static func exerciseBatch01(_ driver: MacOSRestrictedNoViewDriver, scratch: URL, allow: Bool) async throws {
        let bytes = try Data(contentsOf: scratch.appendingPathComponent("Batch01.js"))
        let id = UUID()
        let receipt = StoreRuntimeBridge.Receipt(
            provenance: .init(installation: .init(id: id.uuidString, generation: 0),
                              entry: "src/main.js", projectDigest: "", runtimeDigest: ""),
            artifactDigest: MacOSExtensionBuild.hash(bytes))
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: id, installation: .init(id: id.uuidString, generation: 1),
            receipt: receipt, commandID: "extension:raycast:fixture/batch-01/main",
            capabilities: allow ? feedbackFixtureCapabilities : [],
            launchContext: .init(arguments: ["grants": allow ? "on" : "off"]),
            liveLease: { true })
        try await MacOSNoViewCapabilities.$displayPreferences.withValue(.init(appearance: .light, textSize: .large)) {
            try await driver.run(bytes: bytes, ticket: ticket)
        }
    }

    static func exerciseHUD(_ driver: MacOSRestrictedNoViewDriver, scratch: URL, navigation: Bool) async throws {
        let bytes = try Data(contentsOf: scratch.appendingPathComponent("Batch03HUD.js"))
        let id = UUID(), lease = OSAllocatedUnfairLock(initialState: true)
        let receipt = StoreRuntimeBridge.Receipt(
            provenance: .init(installation: .init(id: id.uuidString, generation: 0),
                              entry: "src/main.js", projectDigest: "", runtimeDigest: ""),
            artifactDigest: MacOSExtensionBuild.hash(bytes))
        let grants: Set<String> = navigation ? [MacOSNoViewCapabilities.toast, MacOSNoViewCapabilities.closeWindow] : [MacOSNoViewCapabilities.toast]
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: id, installation: .init(id: id.uuidString, generation: 1),
            receipt: receipt, commandID: "extension:raycast:fixture/batch-03/main", capabilities: grants,
            launchContext: .init(arguments: ["navigation": navigation ? "on" : "off"]),
            macOSLease: lease, liveLease: { lease.withLock { $0 } })
        try await driver.run(bytes: bytes, ticket: ticket)
    }

    static func exerciseReactView(scratch: URL, helper: URL, chooseGroup: Bool) throws {
        let script = try String(contentsOf: scratch.appendingPathComponent("Batch03React.js"), encoding: .utf8)
        let mailbox = MacOSReviewedViewSession.Mailbox()
        var snapshots: [String] = []
        do {
            try MacOSReviewedViewSession.run(helper: helper, source: script, process: .init(), timeout: .seconds(4),
                mailbox: mailbox, isCurrent: { true }) { detail, revision in
                    snapshots.append(detail.markdown)
                    let actionID = chooseGroup ? "counter" : "increment"
                    mailbox.submit(revision < 2 ? .action(.action(actionID)) : .finish, revision: revision)
                }
        } catch MacOSReviewedViewSession.Failure.invalidEvent where chooseGroup && snapshots == ["count:0"] {
            return
        }
        guard !chooseGroup, snapshots == ["count:0", "count:1", "count:2"] else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    static func exerciseViewFeedback(_ mode: String, helper: URL) throws {
        let source = """
        const copy = { id: "copy", title: "Copy", style: "regular" };
        const retry = { id: "retry", title: "Retry", style: "regular" };
        var __keylaneCommandExports = {
            default: () => ({
                markdown: "prompt", actions: [copy],
                confirmation: { title: "Continue?", acceptTitle: "Continue" }
            }),
            onEvent: async event => {
                await Promise.resolve();
                if (event.kind === "confirm") {
                    return { markdown: "accepted", actions: [copy], toast: { title: "Completed", primary: retry } };
                }
                if (event.kind === "dismiss") return { markdown: "dismissed", actions: [] };
                if (event.kind === "toastAction" && event.actionID === "retry") {
                    return { markdown: "retried", actions: [] };
                }
                throw new Error("Unexpected event");
            }
        };
        """
        let mailbox = MacOSReviewedViewSession.Mailbox()
        var observed = [String]()
        do {
            try MacOSReviewedViewSession.run(helper: helper, source: source, process: .init(), timeout: .seconds(4),
                mailbox: mailbox, isCurrent: { true }) { detail, revision in
                    observed.append(detail.markdown)
                    let selection: MacOSReviewedViewSession.Mailbox.Selection
                    switch (mode, revision) {
                    case ("view-session-feedback-dismiss", 0): selection = .action(.dismiss)
                    case ("view-session-feedback-blocked", 0): selection = .action(.action("copy"))
                    case (_, 0): selection = .action(.confirm)
                    case ("view-session-feedback-blocked-toast", 1): selection = .action(.toastAction("copy"))
                    case ("view-session-feedback-confirm-toast", 1): selection = .action(.toastAction("retry"))
                    default: selection = .finish
                    }
                    mailbox.submit(selection, revision: revision)
                }
        } catch MacOSReviewedViewSession.Failure.invalidEvent
            where mode == "view-session-feedback-blocked" || mode == "view-session-feedback-blocked-toast" {
            let expected = mode == "view-session-feedback-blocked" ? ["prompt"] : ["prompt", "accepted"]
            guard observed == expected else { throw CocoaError(.fileReadCorruptFile) }
            return
        }
        let expected = mode == "view-session-feedback-dismiss" ? ["prompt", "dismissed"] : ["prompt", "accepted", "retried"]
        guard observed == expected else { throw CocoaError(.fileReadCorruptFile) }
    }

    static func exerciseViewSession(_ mode: String, helper: URL) throws {
        let source = """
        let count = 0;
        const root = () => ({ markdown: `count:${count}`, actions: [
            { id: "advance", title: "Advance", style: "regular" }
        ] });
        var __keylaneCommandExports = {
            default: root,
            onEvent: async event => {
                await Promise.resolve();
                if (event.kind === "action" && event.actionID === "advance") {
                    count++;
                    return { markdown: `detail:${count}`, actions: [] };
                }
                if (event.kind === "back") return root();
                throw new Error("Unexpected event");
            }
        };
        """
        let process = MacOSOwnedHelperProcess()
        let mailbox = MacOSReviewedViewSession.Mailbox()
        var observed = [String]()
        var current = true
        do {
            try MacOSReviewedViewSession.run(helper: helper, source: source, process: process, timeout: .seconds(4),
                                               mailbox: mailbox, isCurrent: { current }) { detail, revision in
                observed.append(detail.markdown)
                let selection: MacOSReviewedViewSession.Mailbox.Selection
                switch (mode, observed.count) {
                case ("view-session-updates", 1): selection = .action(.action("advance"))
                case ("view-session-updates", 2): selection = .action(.back)
                case ("view-session-stale-action", 1), ("view-session-stale-action", 2): selection = .action(.action("advance"))
                case ("view-session-revoked", 1):
                    current = false
                    selection = .action(.action("advance"))
                default: selection = .finish
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(75)) {
                    _ = mailbox.submit(.finish, revision: revision - 1)
                    mailbox.submit(selection, revision: revision)
                }
            }
        } catch MacOSReviewedViewSession.Failure.invalidEvent where mode == "view-session-stale-action" {
            guard observed == ["count:0", "detail:1"] else { throw CocoaError(.fileReadCorruptFile) }
            return
        } catch MacOSReviewedViewSession.Failure.retired where mode == "view-session-revoked" {
            guard observed == ["count:0"] else { throw CocoaError(.fileReadCorruptFile) }
            return
        }
        guard mode == "view-session-updates", observed == ["count:0", "detail:1", "count:1"] else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    static func exerciseBatch02(_ driver: MacOSRestrictedNoViewDriver, scratch: URL, mode: String) async throws {
        let bytes = try Data(contentsOf: scratch.appendingPathComponent("Batch02.js"))
        // All calls use the same temporary installation and a fresh one-shot ticket.
        let id = "00000000-0000-4000-8000-000000000002"
        let receipt = StoreRuntimeBridge.Receipt(
            provenance: .init(installation: .init(id: id, generation: 0),
                              entry: "src/main.js", projectDigest: "", runtimeDigest: ""),
            artifactDigest: MacOSExtensionBuild.hash(bytes))
        let fields = try JSONDecoder().decode([RaycastExtensionManifest.Field].self,
            from: Data(#"[{"name":"label","type":"textfield","title":"Label","required":true,"default":"fallback"},{"name":"secret","type":"password"},{"name":"file","type":"file"},{"name":"directory","type":"directory"},{"name":"application","type":"appPicker"}]"#.utf8))
        guard let app = RaycastApplicationValue(url: URL(fileURLWithPath: "/fixture/Test.app"),
                                                name: "Fixture", bundleId: "org.keylane.tests.synthetic") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var context = StoreGuestLaunchContext(arguments: ["mode": mode],
            ordinaryPreferences: ["label": .text("chosen"), "file": .text("/fixture/document.txt"),
                                  "directory": .text("/fixture"), "application": .application(app)], preferenceFields: fields)
        context.passwordValues = ["secret": "synthetic-fixture-value"]
        var grants: Set<String> = []
        if mode != "denied" {
            grants = [MacOSNoViewCapabilities.preferences, MacOSNoViewCapabilities.openPreferences,
                      MacOSNoViewCapabilities.diagnostics, MacOSReviewedRaycastCache.capability,
                      MacOSReviewedRaycastLocalStorage.capability]
            if mode != "ordinary-only" {
                grants.formUnion([MacOSNoViewCapabilities.secretPreferences, MacOSNoViewCapabilities.selectedPreferences])
            }
        }
        let lease = OSAllocatedUnfairLock(initialState: true)
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: UUID(), installation: .init(id: id, generation: 1),
            receipt: receipt, commandID: "extension:raycast:fixture/batch-02/main", capabilities: grants,
            launchContext: context, macOSLease: lease, liveLease: { lease.withLock { $0 } })
        do {
            try await driver.run(bytes: bytes, ticket: ticket)
            if mode == "failed" { throw CocoaError(.fileReadCorruptFile) }
        } catch MacOSOwnedHelperProcess.Failure.failed where mode == "failed" {
            return
        }
    }

    @MainActor private final class ObservedEffects {
        var history: [String] = []
        var onLive: (() -> Void)?
        var diagnostics: [MacOSNoViewCapabilities.Diagnostic] = []
        var launches: [MacOSReviewedCommandLifecycle.Launch] = []
        func record(_ effect: MacOSNoViewCapabilities.Presentation) {
            switch effect {
            case .launchCommand(_, _, _, let launch):
                launches.append(launch); history.append("launch:" + launch.command)
            case .commandMetadata(_, _, _, let metadata): history.append("metadata:" + (metadata.subtitle ?? ""))
            case .diagnostics(_, _, let samples): diagnostics.append(contentsOf: samples)
            case .openPreferences(_, _, let command): history.append(command ?? "extension preferences")
            case .clearSearch(let scroll): history.append("clear:" + String(scroll))
            case .popToRoot(let clear): history.append("root:" + String(clear))
            case .closeWindow(let clear, let behavior):
                history.append("close:" + String(clear) + (behavior == .default ? "" : ":" + behavior.rawValue))
            case .desktop: break
            case .copy(let text): history.append(text)
            case .celebrate, .playAsset: preconditionFailure("Unexpected celebration or audio")
            case .toast(let presentation): history.append(presentation.title)
            case .liveToast(_, let presentation, _):
                history.append("live:" + (presentation?.title ?? "<hide>"))
                if let onLive { onLive() }
            case .interactiveToast(_, _, _, _, let reply): reply(0)
            case .finishLiveToast(_, let keep, _): history.append("finish:" + String(keep))
            }
        }
    }

    @MainActor private static func exerciseLiveToast(_ mode: String, driver: MacOSRestrictedNoViewDriver,
                                                    observed: ObservedEffects) async throws {
        let status = mode == "live-toast-failure" ? "throw new Error('fixture');" : ""
        let bytes = Data("""
            globalThis.__keylaneCommandExports = {default: async () => {
                if (!keylane.toast('{"operation":"show","id":1,"title":"Tossing","style":"ANIMATED"}')) throw Error();
                await new Promise(resolve => setTimeout(resolve, 100));
                \(status)
                if (!keylane.toast('{"operation":"update","id":1,"title":"Heads","style":"SUCCESS"}')) throw Error();
            }};
            """.utf8)
        let id = UUID(), installation = StoreRuntimeBridge.Installation(id: id.uuidString, generation: 1)
        let receipt = StoreRuntimeBridge.Receipt(
            provenance: .init(installation: installation, entry: "src/main.js", projectDigest: "", runtimeDigest: ""),
            artifactDigest: MacOSExtensionBuild.hash(bytes))
        let lease = OSAllocatedUnfairLock(initialState: true)
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: id, installation: installation, receipt: receipt,
            commandID: "synthetic-toast", capabilities: [MacOSNoViewCapabilities.toast,
                MacOSNoViewCapabilities.liveToast, MacOSNoViewCapabilities.timers], launchContext: .init(),
            macOSLease: lease, liveLease: { lease.withLock { $0 } })
        if mode == "live-toast-revoked" {
            observed.onLive = {
                // Revoke as soon as the first MainActor publication releases the lease.
                Task { @MainActor in lease.withLock { $0 = false } }
            }
        }
        do {
            try await driver.run(bytes: bytes, ticket: ticket)
        } catch {
            guard mode != "live-toast", observed.history == ["live:Tossing", "finish:false"] else { throw error }
            return
        }
        guard mode == "live-toast", observed.history == ["live:Tossing", "live:Heads", "finish:true"]
        else { throw CocoaError(.fileReadCorruptFile) }
    }

    private static let feedbackFixtureCapabilities: Set<String> = MacOSNoViewCapabilities.navigation.union([
        MacOSNoViewCapabilities.preferences, MacOSNoViewCapabilities.toast, MacOSNoViewCapabilities.clipboard
    ])

    @MainActor private static func exerciseCapabilities(_ mode: String, driver: MacOSRestrictedNoViewDriver,
                                                       observed: ObservedEffects) async throws {
        let expected = ["M2 fixture", "ordinary only"] + (mode == "default-async" ? ["clear:true", "root:false"] : [])
        let denied = mode == "capability-denied"
        let throwsAfterEffects = ["capability-error", "default-rejection", "default-pending"].contains(mode)
        let revoked = mode == "capability-revoked"
        let effects = denied ? """
        if (keylane.preferences.label !== undefined || keylane.copy || keylane.toast || keylane.clearSearch || keylane.popToRoot) throw Error();
        """ : """
        if (keylane.preferences.label !== "ordinary only") throw Error();
        if (!keylane.toast(JSON.stringify({operation:"show",id:1,title:"M2 fixture",style:"SUCCESS"}))) throw Error();
        if (!keylane.copy(keylane.preferences.label)) throw Error();
        """
        let script: String
        switch mode {
        case "default-async":
            script = """
            var __keylaneCommandExports = {default: async (props) => {
                if (!Object.isFrozen(props.arguments) || !Object.isFrozen(keylane.environment)
                    || keylane.environment.appearance !== "dark" || keylane.environment.textSize !== "large") throw Error();
                await Promise.resolve();
                \(effects)
                if (!keylane.clearSearch("true") || !keylane.popToRoot("false")) throw Error();
            }};
            """
        case "default-rejection":
            script = """
            var __keylaneCommandExports = {default: async () => {
                await Promise.resolve();
                \(effects)
                throw Error();
            }};
            """
        case "default-pending":
            script = """
            var __keylaneCommandExports = {default: async () => {
                \(effects)
                await new Promise(() => {});
            }};
            """
        default:
            script = effects + (throwsAfterEffects ? "\nthrow Error();" : "")
        }
        let id = UUID(), bytes = Data(script.utf8)
        let receipt = StoreRuntimeBridge.Receipt(
            provenance: .init(installation: .init(id: id.uuidString, generation: 0), entry: "src/main.js",
                              projectDigest: "", runtimeDigest: ""), artifactDigest: MacOSExtensionBuild.hash(bytes))
        let lease = OSAllocatedUnfairLock(initialState: !revoked)
        let ticket = StoreGuestRunTicket(id: UUID(), profileID: id, installation: .init(id: id.uuidString, generation: 1),
            receipt: receipt, commandID: "first-party", capabilities: denied ? [] : feedbackFixtureCapabilities,
            launchContext: .init(ordinaryPreferences: ["label": .text("ordinary only")]),
            macOSLease: lease, liveLease: { lease.withLock { $0 } })
        do {
            let display: MacOSNoViewCapabilities.DisplayPreferences? = mode == "default-async"
                ? .init(appearance: .dark, textSize: .large) : nil
            try await MacOSNoViewCapabilities.$displayPreferences.withValue(display) {
                try await driver.run(bytes: bytes, ticket: ticket)
            }
            guard !throwsAfterEffects, !revoked, observed.history == (denied ? [] : expected) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        } catch MacOSOwnedHelperProcess.Failure.failed where throwsAfterEffects && observed.history.isEmpty {
            return
        } catch MacOSRestrictedNoViewDriver.Failure.rejected where revoked && observed.history.isEmpty {
            return
        }
    }

    // Synthetic protected head. The on-disk registry and artifact verifier are
    // the real implementations, with the isolated M1 storage tested separately.
    private final class Anchor: RaycastStoreRegistryAnchor, @unchecked Sendable {
        private let lock = NSLock()
        private var head: String?
        func verify(expectedDigest: String?) throws {
            try lock.withLock {
                guard head == expectedDigest else { throw CocoaError(.fileReadCorruptFile) }
            }
        }
        func advance(previousDigest: String?, to nextDigest: String) throws {
            try lock.withLock {
                guard head == previousDigest else { throw CocoaError(.fileWriteUnknown) }
                head = nextDigest
            }
        }
    }

    private struct Trust: RaycastStoreArtifactTrust {
        let seal: RaycastStoreArtifactSeal
        let admission: MacOSExtensionRunAdmission
        func verify(bytes: Data, source: RaycastStoreSource, installationID: UUID) throws -> RaycastStoreTrustedDescription {
            try seal.verify(bytes: bytes, source: source, installationID: installationID)
        }
        func quarantine(installationID: UUID, before generation: UInt64) throws {
            admission.quarantine(installationID: installationID, before: generation)
        }
        func revoke(installationID: UUID, before generation: UInt64) async throws {
            await admission.revoke(installationID: installationID, before: generation)
        }
    }

    private actor FixtureDataHTTP {
        var trace: [String] = []
        func events() -> [String] { trace }

        nonisolated func transport() -> MacOSReviewedHTTP {
            MacOSReviewedHTTP(hosts: ["fixture.example"], resolve: { _ in [IPv4Address("93.184.216.34")!] },
                exchange: { destination, _, bytes in try await self.exchange(destination.target, bytes: bytes) },
                openStream: { destination, _, _ in try await self.stream(destination.target) })
        }

        func stream(_ target: String) throws -> MacOSReviewedHTTPBodyStream.Source {
            trace.append("stream:" + target)
            guard target == "/large-array" else { throw MacOSReviewedHTTP.Failure.denied }
            let rows = (1...48).map { ["sequence": $0, "label": String(repeating: "汉", count: 1000)] as [String: Any] }
            let body = try JSONSerialization.data(withJSONObject: rows)
            let raw = Data("HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body
            let cursor = OSAllocatedUnfairLock(initialState: 0)
            return .init(read: {
                cursor.withLock { index in
                    let end = min(index + 8192, raw.count)
                    let chunk = MacOSReviewedHTTPBodyStream.Chunk(bytes: Data(raw[index..<end]), end: end == raw.count)
                    index = end
                    return chunk
                }
            }, close: {})
        }

        func exchange(_ target: String, bytes: Data) async throws -> Data {
            trace.append("request:" + target)
            if target == "/write" {
                guard bytes.starts(with: Data("POST /write HTTP/1.1".utf8)), bytes.suffix(3) == Data([0, 128, 255]),
                      bytes.range(of: Data("content-type: application/octet-stream\r\n".utf8)) != nil
                else { throw MacOSReviewedHTTP.Failure.response }
            }
            if target == "/auth" {
                guard bytes.starts(with: Data("GET /auth HTTP/1.1".utf8)),
                      bytes.range(of: Data("authorization: Bearer synthetic-only.fixture\r\n".utf8)) != nil
                else { throw MacOSReviewedHTTP.Failure.response }
            }
            if target == "/old" {
                do { try await Task.sleep(for: .milliseconds(600)) }
                catch { trace.append("aborted:" + target); throw error }
            }
            let body: Data
            let contentType: String
            if target == "/favicon.ico" {
                body = Data([0, 128, 255])
                contentType = "image/x-icon"
            } else {
                body = Data(#"{"value":"RESULT"}"#.replacingOccurrences(of: "RESULT", with: String(target.dropFirst())).utf8)
                contentType = "application/json"
            }
            trace.append("completed:" + target)
            return Data("HTTP/1.1 200 OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body
        }
    }

    private static func exerciseDataAccess(mode: String, admission: MacOSExtensionRunAdmission,
                                           context: RaycastStoreInstallCoordinator.RunContext, profileID: UUID,
                                           seal: RaycastStoreArtifactSeal, driver: MacOSRestrictedNoViewDriver) async throws {
        let allowed = mode == "view-production-b04-data-allowed"
        let closes = mode == "view-production-b04-data-close"
        let mailbox = MacOSReviewedViewSession.Mailbox()
        var frames: [String] = []
        let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox) { snapshot, revision in
            frames.append(snapshot.markdown)
            if closes {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(150))
                    mailbox.submit(.finish, revision: revision)
                }
                return
            }
            let fields = snapshot.markdown.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count == 6 else { mailbox.submit(.finish, revision: revision); return }
            let action: String?
            if !allowed {
                if snapshot.markdown == "old|http-denied|-|asset-denied|sql-denied|0" { mailbox.submit(.finish, revision: revision) }
                return
            } else if fields[0] == "old" {
                action = "Switch"
            } else if fields[1] != "new" {
                action = nil
            } else if fields[3] == "2" {
                action = "More"
            } else if fields[5] == "0" {
                action = "Probe"
            } else if fields[2] == "0,128,255" {
                mailbox.submit(.finish, revision: revision)
                action = nil
            } else {
                action = nil
            }
            if let action, let item = snapshot.actions.first(where: { $0.title == action }) {
                mailbox.submit(.action(.action(item.id)), revision: revision)
            }
        }
        try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
            try await admission.start(context, profileID: profileID, seal: seal, driver: driver)
        }
        if closes {
            guard frames == ["old|-|-|2|测试:0,128,255|0"] else { throw CocoaError(.fileReadCorruptFile) }
            return
        }
        let expected = allowed ? "new|new|0,128,255|2,4|测试:0,128,255|4" : "old|http-denied|-|asset-denied|sql-denied|0"
        guard frames.last == expected, !frames.contains(where: { $0.contains("|old|") }) else {
            FileHandle.standardError.write(Data(String(describing: frames).utf8))
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private static func exerciseMenu(mode: String, admission: MacOSExtensionRunAdmission,
                                     context: RaycastStoreInstallCoordinator.RunContext, profileID: UUID,
                                     seal: RaycastStoreArtifactSeal, driver: MacOSRestrictedNoViewDriver) async throws {
        let mailbox = MacOSReviewedViewSession.Mailbox()
        let isPublic = mode.hasSuffix("countdown")
        let background = mode.hasSuffix("background")
        let invalid = mode.hasSuffix("invalid")
        let rightClick = mode.hasSuffix("right-click")
        let alternate = mode.hasSuffix("alternate") || rightClick
        let input = MacOSReviewedCommandLifecycle.Input(type: background ? .background : .userInitiated,
            context: #"{"label":"测试"}"#, fallbackText: "fallback")
        let context = RaycastStoreInstallCoordinator.RunContext(installation: context.installation, commandID: context.commandID,
            artifact: context.artifact, registry: context.registry, input: input)
        var clicked = false
        var loading = false
        var completed = false
        let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox) { frame, revision in
            if frame.isLoading == true { loading = true; return }
            guard let menu = frame.menu, menu.visible else { mailbox.submit(.finish, revision: revision); return }
            if isPublic {
                guard let config = menu.items.first, config.enabled == true, config.title == "Configure Command",
                      config.shortcut?.key == "," else { mailbox.submit(.finish, revision: revision); return }
                if !clicked { clicked = mailbox.submit(.action(.menuAction(config.id)), revision: revision) }
                else { completed = true; mailbox.submit(.finish, revision: revision) }
                return
            }
            guard menu.title == (alternate && clicked ? (rightClick ? "Alternate right-clicked" : "Alternate clicked") : "menu"), menu.tooltip == (background ? "background" : "userInitiated"),
                  let section = menu.items.first, let items = section.children?.first?.children,
                  items.count == 3, items[1].kind == .separator, items[0].shortcut?.modifiers == ["cmd", "shift"],
                  let option = items[0].alternates?.first, option.enabled == true, option.title == "Alternate" else {
                mailbox.submit(.finish, revision: revision); return
            }
            if background || clicked {
                completed = true
                mailbox.submit(.finish, revision: revision)
            } else {
                clicked = mailbox.submit(.action(.menuAction(invalid ? items[2].id : alternate ? option.id : items[0].id, rightClick: rightClick)), revision: revision)
            }
        }
        do {
            try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                try await admission.start(context, profileID: profileID, seal: seal, driver: driver)
            }
        } catch MacOSReviewedViewSession.Failure.invalidEvent where invalid && loading && clicked { return }
        guard completed, !invalid, isPublic || loading, clicked != background else { throw CocoaError(.fileReadCorruptFile) }
    }

    private static func exerciseGridForm(denied: Bool, admission: MacOSExtensionRunAdmission,
                                         context: RaycastStoreInstallCoordinator.RunContext, profileID: UUID,
                                         seal: RaycastStoreArtifactSeal, driver: MacOSRestrictedNoViewDriver) async throws {
        let mailbox = MacOSReviewedViewSession.Mailbox()
        var failed = false
        var ended = false
        let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox) { frame, revision in
            func send(_ event: MacOSReviewedViewSession.Event) {
                if !mailbox.submit(.action(event), revision: revision) { failed = true }
            }
            let save = frame.actions.first?.id ?? ""
            let input: [String: MacOSReviewedViewSession.FieldValue] = [
                "name": .text("中文"), "note": .text("A\nB"), "accepted": .toggle(true),
                "kind": .text("b"), "tags": .tags(["one"]), "day": .text("2026-11-23"), "secret": .text("abc"),
            ]
            switch revision {
            case 0:
                guard frame.list?.grid?.columns == 4, frame.list?.grid?.aspectRatio == 1.5, frame.list?.sections.first?.grid?.columns == 3,
                      frame.list?.rows.first?.glyph == "🚀", frame.list?.rows.last?.color == "#123456",
                      frame.list?.matchingSections("火箭").flatMap(\.rows).count == 1,
                      frame.list?.dropdown?.sections.first?.title == "Sections", let pick = frame.actions.last else { break }
                send(.pickDate(pick.id, value: "2026-11-23T12:00:00Z")); return
            case 1:
                guard frame.navigationTitle == "2026-11-23T12:00:00.000Z" else { break }
                send(.listQuery("火箭")); return
            case 2:
                guard frame.list?.searchText == "火箭", !save.isEmpty else { break }
                send(.action(save)); return
            case 3:
                guard let form = frame.form, form.fields.count == 10,
                      form.fields.first(where: { $0.id == "secret" })?.value == nil,
                      form.fields.first(where: { $0.id == "name" })?.link == "https://example.com/help" else { break }
                if denied { send(.formEdit("file", value: .tags(["/private/tmp/not-a-real-file"]))); return }
                var invalid = input
                invalid["name"] = .text("")
                send(.formSubmit(save, values: invalid)); return
            case 4:
                guard frame.form?.fields.first(where: { $0.id == "name" })?.error != nil else { break }
                send(.formEdit("name", value: .text("中文"))); return
            case 5:
                guard frame.navigationTitle == "Editor:中文", frame.form?.fields.allSatisfy({ $0.error == nil }) == true else { break }
                send(.formFocus("name", value: .text("中文"))); return
            case 6:
                guard frame.form?.fields.first?.info == "focus:中文;", let refFocus = frame.actions.dropFirst().first else { break }
                send(.action(refFocus.id)); return
            case 7:
                guard frame.form?.fields.first(where: { $0.id == "name" })?.focusRequest == 2 else { break }
                send(.formEdit("name", value: .text("中文"), blur: true)); return
            case 8:
                guard frame.form?.fields.first?.info == "focus:中文;blur:中文;", let hookFocus = frame.actions.last else { break }
                send(.action(hookFocus.id)); return
            case 9:
                guard frame.form?.fields.first(where: { $0.id == "note" })?.focusRequest == 3,
                      let refFocus = frame.actions.dropFirst().first else { break }
                send(.action(refFocus.id)); return
            case 10:
                guard frame.form?.fields.first(where: { $0.id == "name" })?.focusRequest == 4 else { break }
                send(.formFocus("name", value: .text("中文"))); return
            case 11:
                guard frame.form?.fields.first?.info == "focus:中文;blur:中文;focus:中文;" else { break }
                send(.formSubmit(save, values: input)); return
            case 12:
                guard frame.markdown == "中文|A\nB|true|b|one|2026-11-23T00:00:00.000Z|accepted" else { break }
                send(.back); return
            case 13:
                guard frame.form != nil else { break }
                send(.back); return
            case 14:
                ended = frame.list?.searchText == "火箭" && frame.list?.grid != nil
                mailbox.submit(.finish, revision: revision)
                return
            default: break
            }
            failed = true
            FileHandle.standardError.write(Data("Unexpected batch 06 frame \(revision) \(frame.navigationTitle ?? "-")\n".utf8))
            mailbox.submit(.finish, revision: revision)
        }
        do {
            try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                try await admission.start(context, profileID: profileID, seal: seal, driver: driver)
            }
        } catch MacOSReviewedViewSession.Failure.invalidEvent where denied && !failed { return }
        guard !failed, ended, !denied else { throw CocoaError(.fileReadCorruptFile) }
    }

    private static func exerciseFormState(allowed: Bool, admission: MacOSExtensionRunAdmission,
                                          context: RaycastStoreInstallCoordinator.RunContext, profileID: UUID,
                                          seal: RaycastStoreArtifactSeal, driver: MacOSRestrictedNoViewDriver,
                                          launches: ClosedRange<Int> = 0...2, storedValue: Bool? = nil) async throws {
        typealias Session = MacOSReviewedViewSession
        let file = "/selection/00000000-0000-0000-0000-000000000001"
        for launch in launches {
            let mailbox = Session.Mailbox()
            var complete = false
            let presentation = Session.Presentation(mailbox: mailbox) { frame, revision in
                func finish(_ valid: Bool) { complete = valid; mailbox.submit(.finish, revision: revision) }
                let fields = frame.form?.fields ?? []
                let name = fields.first { $0.id == "name" }
                let save = frame.actions.first?.id ?? ""
                let reset = frame.actions.last?.id ?? ""
                let valid = fields.first { $0.id == "note" }?.enableMarkdown == true
                    && fields.first { $0.id == "password" }?.value == nil
                    && fields.first { $0.id == "files" }?.value == nil
                func send(_ event: Session.Event) {
                    if !mailbox.submit(.action(event), revision: revision) { finish(false) }
                }
                func submit(_ text: String) {
                    send(.formSubmit(save, values: ["name": .text(text), "note": .text(""),
                        "password": .text("synthetic"), "files": .tags([file])]))
                }
                switch (launch, revision) {
                case (0, 0) where valid && name?.initial == .text("initial"): send(.formEdit("name", value: .text("changed")))
                case (0, 1) where name?.initial == .text("changed"): send(.action(reset))
                case (0, 2) where valid && name?.initial == .text("initial") && fields.filter({ $0.resetRequest != nil }).count == 3:
                    send(.action(reset))
                case (0, 3) where name?.resetRequest == 4: submit("remember-me")
                case (0, 4): finish(frame.markdown == "submitted")
                case (1, 0) where valid && name?.initial == .text(allowed ? "remember-me" : "initial"): submit("rejected")
                case (1, 1): finish(valid)
                case (2, 0): finish(valid && name?.initial == .text((storedValue ?? allowed) ? "remember-me" : "initial"))
                default:
                    FileHandle.standardError.write(Data("Unexpected Form state at launch \(launch) revision \(revision)\n".utf8))
                    finish(false)
                }
            }
            try await Session.$presentation.withValue(presentation) {
                try await admission.start(context, profileID: profileID, seal: seal, driver: driver)
            }
            guard complete else { throw CocoaError(.fileReadCorruptFile) }
        }
    }

    private static func exerciseDropdownPersistence(allowed: Bool, admission: MacOSExtensionRunAdmission,
                                                    context: RaycastStoreInstallCoordinator.RunContext, profileID: UUID,
                                                    seal: RaycastStoreArtifactSeal, driver: MacOSRestrictedNoViewDriver) async throws {
        for launch in 0...1 {
            let mailbox = MacOSReviewedViewSession.Mailbox()
            var results: [String] = []
            var values: [[String]] = []
            let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox) { frame, revision in
                results.append(frame.list?.rows.first?.title ?? "-")
                values.append(frame.list?.dropdown?.options.map(\.value) ?? [])
                if launch == 1 { mailbox.submit(.finish, revision: revision); return }
                switch revision {
                case 0: mailbox.submit(.action(.listDropdownQuery("other")), revision: revision)
                case 1: mailbox.submit(.action(.listDropdown("other")), revision: revision)
                default: mailbox.submit(.finish, revision: revision)
                }
            }
            try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                try await admission.start(context, profileID: profileID, seal: seal, driver: driver)
            }
            let expected = launch == 0 ? ["all:", "all:other", "other:other"] : [allowed ? "other:" : "all:"]
            let expectedOptions = launch == 0 ? [["all", "other"], ["other"], ["other"]] : [["all", "other"]]
            guard results == expected, values == expectedOptions else {
                FileHandle.standardError.write(Data("Dropdown \(launch), \(results) \(values)\n".utf8))
                throw CocoaError(.fileReadCorruptFile)
            }
        }
    }

    private static func exerciseList(mode: String, admission: MacOSExtensionRunAdmission,
                                     context: RaycastStoreInstallCoordinator.RunContext, profileID: UUID,
                                     seal: RaycastStoreArtifactSeal, driver: MacOSRestrictedNoViewDriver) async throws {
        let allowed = mode == "view-production-b05-list"
        let stale = mode == "view-production-b05-stale"
        let chmod = mode == "view-production-b05-chmod"
        let mailbox = MacOSReviewedViewSession.Mailbox()
        var step = 0
        var artwork: MacOSReviewedViewSession.ArtworkAccess?
        var mismatch = ""
        var imageTask: Task<Bool, Never>?
        let finish: (Int) -> Void = { mailbox.submit(.finish, revision: $0) }
        var chmodCopied = false
        let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox, artwork: { artwork = $0 },
            desktopInteraction: { interaction, current in
                guard chmod, current(), case .operation(let action) = interaction, action.kind == .copy,
                      action.text == "chmod 755" else { return nil }
                chmodCopied = true
                return Data("{}".utf8)
            }) { snapshot, revision in
            func expect(_ condition: Bool, _ label: String) -> Bool {
                guard condition else { mismatch = label + " [step \(step)] " + String(describing: snapshot.list?.detail?.markdown); finish(revision); return false }
                return true
            }
            func send(_ event: MacOSReviewedViewSession.Event) {
                if mailbox.submit(.action(event), revision: revision) { step += 1 }
            }
            func action(titled title: String) {
                guard let id = snapshot.actions.first(where: { $0.title == title })?.id else {
                    mismatch = "Missing " + title; finish(revision); return
                }
                send(.action(id))
            }
            if chmod {
                let list = snapshot.list
                switch step {
                case 0:
                    if expect(list?.rows.map(\.id) == ["755", "rwxrwx---", "4755", "drwxr-xr-x", "lrwxrwxrwx", "120777", "6", "rw-"], "pinned examples") {
                        action(titled: "Use Example")
                    }
                case 1:
                    if expect(list?.searchText == "755" && list?.detail?.markdown.contains("rwxr-xr-x") == true &&
                        list?.detail?.metadata.compactMap(\.title).contains("Owner") == true, "conversion") {
                        action(titled: "Copy Chmod Command")
                    }
                case 2: if chmodCopied { send(.listQuery("invalid")) }
                case 3:
                    if expect(list?.rows.first?.subtitle == "Not a valid mode", "invalid input") { finish(revision) }
                default: finish(revision)
                }
                return
            }
            let list = snapshot.list
            switch step {
            case 0:
                guard expect(list?.rows.map(\.id) == ["first", "second"] && list?.selectedID == "first" &&
                    list?.detail?.markdown.hasPrefix("first|first|0|") == true &&
                    list?.sections.first?.subtitle == "本机" && list?.dropdown?.sections.first?.title == "分类" &&
                    list?.rows.first?.accessories?.first?.text == "已就绪" &&
                    list?.matchingSections("cafe 文稿").flatMap(\.rows).map(\.id) == ["first"] &&
                    list?.matchingSections("prjt").flatMap(\.rows).map(\.id) == ["second"], "initial projection") else { return }
                if let source = list?.rows.first?.icon?.source, let artwork {
                    imageTask = Task {
                        let schemeRejected = artwork.link("file:///etc/hosts") == nil
                        let publicLink = artwork.link("https://example.com/fixture") != nil
                        let remote = await artwork.image(source)
                        let local = await artwork.image("pixel.png")
                        let localURI = await artwork.image("file:///assets/pixel.png")
                        let invalid = await artwork.image("../pixel.png")
                        return schemeRejected && publicLink && invalid == nil &&
                            (allowed ? remote == Data([0, 128, 255]) && local != nil && local == localURI : remote == nil && local == nil)
                    }
                }
                if stale { send(.listSelect("missing")); return }
                if !allowed {
                    // Keep the signed lease alive until the denied artwork probe finishes.
                    Task { @MainActor in _ = await imageTask?.value; finish(revision) }
                    return
                }
                send(.listQuery("第二"))
            case 1:
                if expect(list?.searchText == "第二", "query callback") { send(.listSelect("second")) }
            case 2:
                if expect(list?.selectedID == "second" && list?.detail?.metadata.count == 4, "selected row metadata"),
                   let tag = list?.detail?.metadata.compactMap(\.tags).first?.first?.actionID {
                    guard expect(!mailbox.submit(.action(.listMore), revision: revision - 1), "stale revision") else { return }
                    send(.tag(tag))
                } else { finish(revision) }
            case 3:
                if expect(list?.detail?.markdown.contains("second|second|1|") == true, "tag callback") { send(.listMore) }
            case 4:
                if expect(list?.rows.last?.id == "third" && list?.hasMore == false, "pagination") { action(titled: "打开 second") }
            case 5:
                if expect(snapshot.list == nil && snapshot.navigationTitle == "子页面" && snapshot.markdown.contains("pixel.png")
                    && snapshot.metadata?.first?.title == "来源", "pushed document") { send(.back) }
            case 6:
                if expect(list?.selectedID == "second" && list?.searchText == "第二", "return preserves state") { send(.listDropdown("none")) }
            case 7:
                if expect(list?.rows.isEmpty == true && list?.empty?.title == "没有文稿" && list?.dropdown?.value == "none", "dropdown and empty") {
                    action(titled: "Reset")
                }
            case 8:
                if expect(list?.rows.count == 2 && list?.searchText == "", "empty fallback action") { send(.listSelect("second")) }
            case 9:
                guard expect(list?.selectedID == "second", "selection after reset") else { return }
                if list?.detail?.markdown == "second|second|1|second" {
                    Task { @MainActor in _ = await imageTask?.value; finish(revision) }
                }
            default: finish(revision)
            }
        }
        do {
            try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                try await admission.start(context, profileID: profileID, seal: seal, driver: driver)
            }
        } catch MacOSReviewedViewSession.Failure.invalidEvent where stale && step == 1 && mismatch.isEmpty { return }
        catch {
            FileHandle.standardError.write(Data("List step \(step), \(mismatch): \(error)\n".utf8))
            throw error
        }
        let imageOK = await imageTask?.value
        guard mismatch.isEmpty, chmod ? step == 3 : !stale && (allowed ? step == 9 && imageOK == true : imageOK == true),
              artwork?.isCurrent == false else {
            FileHandle.standardError.write(Data("List step \(step), artwork \(String(describing: imageOK)), \(mismatch)\n".utf8))
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private static func exerciseBatch04(mode: String, admission: MacOSExtensionRunAdmission,
                                        context: RaycastStoreInstallCoordinator.RunContext, profileID: UUID,
                                        seal: RaycastStoreArtifactSeal, driver: MacOSRestrictedNoViewDriver) async throws {
        let allowed = mode == "view-production-b04-storage"
        let denied = mode == "view-production-b04-denied"
        let hideBeforeCommit = mode == "view-production-b04-hidden"
        let route = hideBeforeCommit ? ["Store"] : denied ? ["Store", "Use cache"] :
            ["Switch", "Resolve old", "Resolve new", "Advance", "Rollback", "Warm", "Store", "Use cache"]
        let mailbox = MacOSReviewedViewSession.Mailbox()
        var frames: [MacOSReviewedViewSession.Detail] = []
        var visible = true
        let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox, isActive: { visible }) { snapshot, sequence in
            frames.append(snapshot)
            if sequence < route.count, let action = snapshot.actions.first(where: { $0.title == route[sequence] }) {
                mailbox.submit(.action(.action(action.id)), revision: sequence)
                if hideBeforeCommit { visible = false }
            } else {
                mailbox.submit(.finish, revision: sequence)
            }
        }
        do {
            try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                try await admission.start(context, profileID: profileID, seal: seal, driver: driver)
            }
            if hideBeforeCommit { throw CocoaError(.fileReadCorruptFile) }
        } catch is CancellationError where hideBeforeCommit && frames.count == 1 {
            frames = []
            let reopened = MacOSReviewedViewSession.Presentation(mailbox: mailbox) { snapshot, sequence in
                frames.append(snapshot)
                mailbox.submit(.finish, revision: sequence)
            }
            try await MacOSReviewedViewSession.$presentation.withValue(reopened) {
                try await admission.start(context, profileID: profileID, seal: seal, driver: driver)
            }
            guard frames.map(\.markdown) == ["old|-|0|1|-|0|0|0|ab|-|0"],
                  frames.allSatisfy({ $0.storageWrites.requiredCapabilities.isEmpty }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return
        }
        if denied {
            guard frames.map(\.markdown) == [
                "old|-|0|1|-|0|0|0|ab|-|0", "old|-|0|1|-|0|0|0|ab|-|3", "old|-|0|1|-|0|0|0|ab|v:1,v:2|3"
            ], frames.allSatisfy({ $0.storageWrites.requiredCapabilities.isEmpty }) else {
                FileHandle.standardError.write(Data(String(describing: frames.map(\.markdown)).utf8))
                throw CocoaError(.fileReadCorruptFile)
            }
            return
        }
        let expected = [
            "old|-|0|1|-|0|0|0|ab|-|0", "new|-|1|1|-|0|0|0|ab|-|0", "new|-|1|1|-|0|0|0|ab|-|0",
            "new|latest|1|1|-|0|0|0|ab|-|0", "new|latest|1|12|-|0|0|0|ab|-|0",
            "new|latest|1|12|-|0|0|0|ab|-|0", "new|latest|1|12|warm|0|0|0|ab|-|0",
            "new|latest|1|12|warm|1|1|8|ba|-|0", "new|latest|1|12|warm|1|1|8|ba|v:1,v:1|0"
        ]
        guard frames.map(\.markdown) == expected, allowed, frames[7].storageWrites.requiredCapabilities.count == 2 else {
            FileHandle.standardError.write(Data(String(describing: frames.map(\.markdown)).utf8))
            throw CocoaError(.fileReadCorruptFile)
        }
        frames = []
        let reopened = MacOSReviewedViewSession.Presentation(mailbox: mailbox) { snapshot, sequence in
            frames.append(snapshot)
            let selection: MacOSReviewedViewSession.Mailbox.Selection
            if sequence == 0, let cache = snapshot.actions.first(where: { $0.title == "Use cache" }) {
                selection = .action(.action(cache.id))
            } else {
                selection = .finish
            }
            mailbox.submit(selection, revision: sequence)
        }
        try await MacOSReviewedViewSession.$presentation.withValue(reopened) {
            try await admission.start(context, profileID: profileID, seal: seal, driver: driver)
        }
        guard frames.map(\.markdown) == ["old|-|0|1|warm|1|1|8|ba|-|0", "old|-|0|1|warm|1|1|8|ba|v:1,v:1|0"] else {
            FileHandle.standardError.write(Data(String(describing: frames.map(\.markdown)).utf8))
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private static func windowFixture(_ query: MacOSReviewedDesktopAction.Query, writable: Bool = false) -> Data? {
        guard let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001"),
              let window = MacOSReviewedWindow(id: id, active: true,
                  application: .init(name: "Synthetic Window", bundleID: "fixture.editor"),
                  frame: CGRect(x: -40, y: 20, width: 600, height: 400), fullScreen: false,
                  positionable: writable, resizable: writable, fullScreenSettable: writable) else { return nil }
        if query == .activeWindow { return try? JSONEncoder().encode(window) }
        if query == .visibleWindows { return try? JSONEncoder().encode([window]) }
        return nil
    }

    /// Continue the same registered sample beyond the successful core action.
    /// A stale launcher target must not open another helper or publish a frame.
    private static func exerciseInstalledSampleTeardown(
        _ context: RaycastStoreInstallCoordinator.RunContext, admission: MacOSExtensionRunAdmission,
        profileID: UUID, seal: RaycastStoreArtifactSeal, driver: MacOSRestrictedNoViewDriver
    ) async throws {
        let registry = context.registry
        let id = context.installation.id
        let command = context.commandID
        let generation = context.installation.generation
        let mailbox = MacOSReviewedViewSession.Mailbox()
        var published = false
        let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox) { _, revision in
            published = true
            mailbox.submit(.finish, revision: revision)
        }
        func reject(_ target: RaycastStoreInstallCoordinator.RunContext,
                    reason: RaycastStoreDiskRegistry.Failure) async throws {
            do {
                try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                    try await admission.start(target, profileID: profileID, seal: seal, driver: driver)
                }
                throw CocoaError(.fileReadCorruptFile)
            } catch let failure as RaycastStoreDiskRegistry.Failure where failure == reason {}
            guard !published else { throw CocoaError(.fileReadCorruptFile) }
        }

        let disabled = try await registry.setEnabled(installationID: id, expectedGeneration: generation, enabled: false)
        guard disabled.id == id, !disabled.enabled, disabled.generation > generation else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try await reject(context, reason: .stale)
        let disabledTarget = RaycastStoreInstallCoordinator.RunContext(
            installation: disabled, commandID: command, artifact: context.artifact, registry: registry)
        try await reject(disabledTarget, reason: .inactive)

        let enabled = try await registry.setEnabled(installationID: id, expectedGeneration: disabled.generation, enabled: true)
        try await reject(context, reason: .stale)
        let current = try await registry.validate(installationID: id, generation: enabled.generation, commandID: command, capabilities: [])
        let refreshed = RaycastStoreInstallCoordinator.RunContext(
            installation: enabled, commandID: command, artifact: current, registry: registry)
        try await registry.uninstall(installationID: id, expectedGeneration: enabled.generation)
        guard try await registry.installations().isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        try await reject(refreshed, reason: .missing)
    }

    private enum RestartSample: String, CaseIterable {
        case neverActivated, activated, disabled, formSaved, formIndependent

        var isForm: Bool { self == .formSaved || self == .formIndependent }
        var viewMode: String { isForm ? "view-production-b06-form-state" : "view-production-b07-menu" }
    }

    /// Test-only durable head. The receipts and registry format are production,
    /// but this fixture does not enroll a profile or access a system keychain.
    private struct RestartAnchor: RaycastStoreRegistryAnchor {
        let file: URL

        func verify(expectedDigest: String?) throws {
            let current: String?
            do { current = try String(contentsOf: file, encoding: .utf8) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { current = nil }
            guard current == expectedDigest else { throw RaycastStoreDiskRegistry.Failure.anchor }
        }

        func advance(previousDigest: String?, to nextDigest: String) throws {
            try verify(expectedDigest: previousDigest)
            try Data(nextDigest.utf8).write(to: file, options: .atomic)
        }
    }

    private static func fixtureRecipe() throws -> RaycastStoreArtifactSeal.Recipe {
        let build = try MacOSExtensionBuild.Recipe(compilerSHA256: String(repeating: "a", count: 64),
                                                   helperSHA256: String(repeating: "b", count: 64))
        return .init(identifier: "m2-fixture", runtimeDigest: FixtureSigning.digest,
                     qualifiedAPIVersions: [], buildRecipe: build)
    }

    private static func restartSuite(_ sample: RestartSample, scratch: URL) -> String {
        "org.keylane.tests.restart." + scratch.lastPathComponent + "." + sample.rawValue
    }

    private static func restartFolder(_ sample: RestartSample, scratch: URL, create: Bool) throws -> URL {
        let folder = scratch.appendingPathComponent("restart-" + sample.rawValue, isDirectory: true)
        if create {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }
        return folder
    }

    @MainActor
    private static func seedRestart(
        _ sample: RestartSample, folder: URL, preferences: UserDefaults,
        context: RaycastStoreInstallCoordinator.RunContext, admission: MacOSExtensionRunAdmission,
        profileID: UUID, seal: RaycastStoreArtifactSeal, driver: MacOSRestrictedNoViewDriver
    ) async throws {
        let original = context.installation
        try Data(String(original.generation).utf8).write(to: folder.appendingPathComponent("previous-generation"),
                                                          options: .withoutOverwriting)
        switch sample {
        case .neverActivated, .formIndependent:
            break
        case .activated, .disabled:
            try await exerciseMenu(mode: "view-production-b07-menu", admission: admission, context: context,
                                   profileID: profileID, seal: seal, driver: driver)
            MacOSReviewedMenuActivation.remember(context.commandID, preferences: preferences)
            let disabled = try await context.registry.setEnabled(installationID: original.id,
                                                                  expectedGeneration: original.generation, enabled: false)
            if sample == .activated {
                _ = try await context.registry.setEnabled(installationID: original.id,
                                                           expectedGeneration: disabled.generation, enabled: true)
            }
        case .formSaved:
            try await exerciseFormState(allowed: true, admission: admission, context: context, profileID: profileID,
                                        seal: seal, driver: driver, launches: 0...1)
        }
    }

    @MainActor
    private static func exerciseLauncherRestart(seed: Bool, driver: MacOSRestrictedNoViewDriver, scratch: URL) async throws {
        // cfprefsd needs a distinct suite for each scenario, and an actual process
        // exit between writing and reading. No app preference domain is accessed.
        for sample in RestartSample.allCases {
            let suite = restartSuite(sample, scratch: scratch)
            guard let preferences = UserDefaults(suiteName: suite) else { throw CocoaError(.fileReadCorruptFile) }
            defer { if !seed { preferences.removePersistentDomain(forName: suite) } }
            if seed {
                do {
                    try await runThroughRegistry(driver: driver, scratch: scratch, withCapabilities: false,
                                                 viewMode: sample.viewMode, restart: sample, preferences: preferences)
                    guard preferences.synchronize() else { throw CocoaError(.fileWriteUnknown) }
                } catch {
                    preferences.removePersistentDomain(forName: suite)
                    throw error
                }
                continue
            }

            let folder = try restartFolder(sample, scratch: scratch, create: false)
            let publicKey = try P256.Signing.PublicKey(x963Representation: Data(contentsOf: folder.appendingPathComponent("public-key")))
            let seal = try RaycastStoreArtifactSeal(publicKey: publicKey, recipe: fixtureRecipe())
            let admission = MacOSExtensionRunAdmission()
            let registry = try RaycastStoreDiskRegistry(root: folder.appendingPathComponent("registry"),
                trust: Trust(seal: seal, admission: admission), anchor: RestartAnchor(file: folder.appendingPathComponent("fixture-anchor")))
            let installations = try await registry.installations()
            guard let installation = installations.first, installations.count == 1,
                  let command = installation.manifest.commands.first, installation.manifest.commands.count == 1,
                  let previous = try UInt64(String(contentsOf: folder.appendingPathComponent("previous-generation"), encoding: .utf8))
            else { throw CocoaError(.fileReadCorruptFile) }

            let restored = installations.flatMap { value in
                value.manifest.commands.filter {
                    $0.mode == .menuBar && !$0.disabledByDefault
                        && MacOSReviewedMenuActivation.shouldRestore($0.id, installationEnabled: value.enabled, preferences: preferences)
                }
            }
            let remembered = MacOSReviewedMenuActivation.shouldRestore(command.id, installationEnabled: true, preferences: preferences)
            guard remembered == (sample == .activated || sample == .disabled),
                  restored.map(\.id) == (sample == .activated ? [command.id] : [])
            else { throw CocoaError(.fileReadCorruptFile) }

            func reject(_ generation: UInt64, _ reason: RaycastStoreDiskRegistry.Failure) async throws {
                do {
                    _ = try await registry.validate(installationID: installation.id, generation: generation,
                                                    commandID: command.id, capabilities: [])
                    throw CocoaError(.fileReadCorruptFile)
                } catch let failure as RaycastStoreDiskRegistry.Failure where failure == reason {}
            }
            if sample == .disabled || sample == .activated {
                guard installation.generation > previous else { throw CocoaError(.fileReadCorruptFile) }
                try await reject(previous, .stale)
            }
            if sample == .disabled {
                guard !installation.enabled else { throw CocoaError(.fileReadCorruptFile) }
                try await reject(installation.generation, .inactive)
                print("restart-verified:" + sample.rawValue)
                continue
            }

            guard installation.enabled else { throw CocoaError(.fileReadCorruptFile) }
            let artifact = try await registry.validate(installationID: installation.id, generation: installation.generation,
                                                        commandID: command.id, capabilities: [])
            let context = RaycastStoreInstallCoordinator.RunContext(installation: installation, commandID: command.id,
                                                                     artifact: artifact, registry: registry)
            if sample.isForm {
                try await exerciseFormState(allowed: true, admission: admission, context: context, profileID: installation.id,
                    seal: seal, driver: driver, launches: 2...2, storedValue: sample == .formSaved)
            } else {
                try await exerciseMenu(mode: "view-production-b07-background", admission: admission, context: context,
                    profileID: installation.id, seal: seal, driver: driver)
                if sample == .activated {
                    try await exerciseMenu(mode: "view-production-b07-menu", admission: admission, context: context,
                        profileID: installation.id, seal: seal, driver: driver)
                }
            }
            print("restart-verified:" + sample.rawValue)
        }
    }

    private static func runThroughRegistry(driver: MacOSRestrictedNoViewDriver, scratch: URL, withCapabilities: Bool,
                                           viewMode: String? = nil, restart: RestartSample? = nil,
                                           preferences: UserDefaults? = nil) async throws {
        let key = P256.Signing.PrivateKey(), id = UUID(), revision = String(repeating: "a", count: 40)
        let source = try RaycastStoreSource(slug: "m2-fixture", catalog: .init(revision: revision, slugs: ["m2-fixture"]))
        let entry = "src/main.js"
        let script = withCapabilities ? """
        if (keylane.preferences.label !== "protected value") throw Error();
        if (!keylane.toast(JSON.stringify({operation:"show",id:1,title:"sealed toast",style:"SUCCESS"}))) throw Error();
        if (!keylane.copy(keylane.preferences.label)) throw Error();
        """ : "while(true) {}"
        let bytes: Data
        if let viewMode {
            let file = if viewMode.hasSuffix("legacy") { "Batch03LegacyRender.js" }
                else if viewMode.contains("effects") { "Batch03ViewEffects.js" }
                else if viewMode.hasPrefix("view-production-b04-selected-sqlite-") { "Batch04SelectedSQLite.js" }
                else if viewMode.hasPrefix("view-production-b04-stream-") { "Batch04Stream.js" }
                else if viewMode.hasPrefix("view-production-b04-auth-") { "Batch04HTTPAuth.js" }
                else if viewMode.hasPrefix("view-production-b04-write-") { "Batch04HTTPMethods.js" }
                else if viewMode.hasPrefix("view-production-b04-data-") { "Batch04DataAccess.js" }
                else if viewMode.hasPrefix("view-production-b04-") { "Batch04DataHooks.js" }
                else if viewMode == "view-production-b05-chmod" { "Batch05Chmod.js" }
                else if viewMode.hasPrefix("view-production-b05-persist") { "Batch05DropdownStorage.js" }
                else if viewMode == "view-production-b07-countdown" { "Batch07Countdown.js" }
                else if viewMode.hasPrefix("view-production-b07-") { "Batch07Menu.js" }
                else if viewMode.hasPrefix("view-production-b09-") { "Batch09Windows.js" }
                else if viewMode.hasPrefix("view-production-b08-") { "Batch08Desktop.js" }
                else if viewMode.hasPrefix("view-production-b06-form-state") { "Batch06FormState.js" }
                else if viewMode.hasPrefix("view-production-b06-") { "Batch06GridForm.js" }
                else if viewMode.hasPrefix("view-production-b05-") { "Batch05List.js" }
                else { "Batch03NativeView.js" }
            bytes = try Data(contentsOf: scratch.appendingPathComponent(file))
        } else {
            bytes = Data(script.utf8)
        }
        let grants = if viewMode == "view-production-no-grant" { Set<String>() }
            else if viewMode == "view-production-effects" {
                MacOSNoViewCapabilities.navigation.union([MacOSReviewedViewSession.capability, MacOSNoViewCapabilities.toast])
            } else if viewMode?.hasPrefix("view-production-b04-selected-sqlite-") == true {
                Set([MacOSReviewedViewSession.capability] +
                    (viewMode?.hasSuffix("-denied") == true ? [] : [MacOSReviewedViewSession.selectedSQLite]))
            } else if viewMode?.hasPrefix("view-production-b04-stream-") == true {
                Set([MacOSReviewedViewSession.capability] +
                    (viewMode?.hasSuffix("-allowed") == true ? [MacOSReviewedHTTP.capability] : []))
            } else if viewMode?.hasPrefix("view-production-b04-auth-") == true {
                Set([MacOSReviewedViewSession.capability, MacOSReviewedHTTP.capability, MacOSReviewedRaycastCache.capability] +
                    (viewMode?.hasSuffix("-allowed") == true ? [MacOSReviewedHTTP.authenticationCapability] : []))
            } else if viewMode?.hasPrefix("view-production-b04-write-") == true {
                Set([MacOSReviewedViewSession.capability, viewMode?.hasSuffix("-allowed") == true
                    ? MacOSReviewedHTTP.writeCapability : MacOSReviewedHTTP.capability])
            } else if viewMode == "view-production-b04-data-allowed" || viewMode == "view-production-b04-data-close" {
                Set([MacOSReviewedViewSession.capability, MacOSReviewedHTTP.capability,
                     MacOSReviewedRaycastAssets.capability, MacOSNoViewCapabilities.sqlite])
            } else if viewMode == "view-production-b04-storage" || viewMode == "view-production-b04-hidden" {
                Set([MacOSReviewedViewSession.capability, MacOSReviewedRaycastCache.capability, MacOSReviewedRaycastLocalStorage.capability])
            } else if viewMode == "view-production-b07-countdown" {
                Set([MacOSReviewedViewSession.capability, MacOSNoViewCapabilities.preferences,
                     MacOSNoViewCapabilities.openPreferences, MacOSNoViewCapabilities.commandMetadata])
            } else if viewMode?.hasPrefix("view-production-b07-") == true {
                Set([MacOSReviewedViewSession.capability, MacOSReviewedHTTP.capability, MacOSNoViewCapabilities.commandMetadata])
            } else if viewMode?.hasPrefix("view-production-b09-") == true {
                Set([MacOSReviewedViewSession.capability] +
                    (viewMode == "view-production-b09-allowed" ? ["desktop.windows.active.read", "desktop.windows.visible.read"] :
                        viewMode == "view-production-b09-active-only" ? ["desktop.windows.active.read"] :
                        viewMode == "view-production-b09-write" ? ["desktop.windows.active.read", "desktop.windows.write"] :
                        viewMode?.hasPrefix("view-production-b09-browser-") == true ? [MacOSReviewedBrowserSession.contentCapability] : []))
            } else if viewMode?.hasPrefix("view-production-b08-") == true && viewMode != "view-production-b08-no-grant" {
                Set([MacOSReviewedViewSession.capability, "files.select", "files.selection.open", "files.selection.read", "clipboard.read", "clipboard.paste"] +
                    (viewMode == "view-production-b08-history-no-cap" ? [] : ["clipboard.history.read", "files.selection.trash"]))
            } else if viewMode == "view-production-b05-list" {
                Set([MacOSReviewedViewSession.capability, MacOSReviewedHTTP.capability, MacOSReviewedRaycastAssets.capability])
            } else if viewMode?.hasPrefix("view-production-b06-form-state") == true {
                Set([MacOSReviewedViewSession.capability, "files.select"] +
                    (viewMode == "view-production-b06-form-state" ? [MacOSReviewedRaycastCache.capability] : []))
            } else if viewMode == "view-production-b05-persist" {
                Set([MacOSReviewedViewSession.capability, MacOSReviewedRaycastCache.capability])
            } else if viewMode == "view-production-b05-chmod" {
                Set([MacOSReviewedViewSession.capability, MacOSNoViewCapabilities.clipboard])
            } else if viewMode != nil { Set([MacOSReviewedViewSession.capability]) }
            else { withCapabilities ? feedbackFixtureCapabilities : [] }
        let original = Data(#"{"name":"m2-fixture","title":"First party","author":"fixture","platforms":["macOS"],"commands":[{"name":"main","title":"Main","mode":"no-view"}]}"#.utf8)
        var metadata = try JSONSerialization.jsonObject(with: original) as! [String: Any]
        if viewMode != nil {
            metadata["commands"] = [["name": "main", "title": "Main", "mode": "view"]]
        }
        if viewMode?.hasPrefix("view-production-b07-") == true {
            var command: [String: Any] = ["name": "main", "title": "Main", "mode": "menu-bar", "interval": "1m"]
            if viewMode == "view-production-b07-countdown" {
                command["preferences"] = [
                    ["name": "startHour", "type": "textfield", "title": "Start", "default": "00:00"],
                    ["name": "endHour", "type": "textfield", "title": "End", "default": "23:59"],
                    ["name": "includeWeekends", "type": "checkbox", "title": "Include", "default": true],
                ]
            }
            metadata["commands"] = [command]
        }
        if withCapabilities { metadata["preferences"] = [["name":"label","title":"Label","type":"textfield","required":true]] }
        var files = [entry: bytes, "package.json": try JSONSerialization.data(withJSONObject: metadata)]
        let hasData = viewMode?.hasPrefix("view-production-b04-data-") == true
        if hasData {
            files["assets/sample.sqlite"] = try Data(contentsOf: scratch.appendingPathComponent("batch-04-fixture.sqlite"))
            files["assets/rows.json"] = Data(#"{"records":[{"score":-1},{"score":1},{"score":2}]}"#.utf8)
        }
        if viewMode == "view-production-b05-list" || viewMode == "view-production-b05-denied" {
            files["assets/pixel.png"] = Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR1sAAAAASUVORK5CYII=")!
        }
        let tree = files.map { path, data -> [String: Any] in
            let blob = Data("blob \(data.count)\0".utf8) + data
            let digest = Insecure.SHA1.hash(data: blob).map { String(format: "%02x", $0) }.joined()
            return ["path": path, "sha": digest, "size": data.count, "mode": "100644", "type": "blob"]
        } + (files.keys.contains { $0.hasPrefix("assets/") } ? ["src", "assets"] : ["src"]).map { ["path":$0,"sha":revision,"mode":"040000","type":"tree"] }
        let snapshot = try RaycastStoreSnapshot(source: source, treeSHA: revision,
            recursiveTreeJSON: JSONSerialization.data(withJSONObject: ["sha":revision,"truncated":false,"tree":tree]))
        let project = try RaycastStoreBuildProject(source: .init(snapshot: snapshot, files: files),
                                                   supportedRuntimeAPIVersions: [], tarballs: [:], target: .macOSArm64)
        let recipe = try fixtureRecipe()
        let runtime = recipe.runtimeDigest
        guard let recipeBuild = recipe.buildRecipe else { throw CocoaError(.fileReadCorruptFile) }
        let seal = try RaycastStoreArtifactSeal(publicKey: key.publicKey, recipe: recipe)
        let plan = try MacOSExtensionBuild.Plan(files: project.files.map { .init(path: $0.path, body: $0.body) }, entries: [entry])
        let request = try MacOSExtensionBuild.Request(recipe: recipeBuild, plan: plan)
        let built = try MacOSExtensionBuild.Artifact(request: request, reply: .init(id: request.id,
            recipeDigest: recipeBuild.digest, projectDigest: plan.digest, commands: [.init(path: entry, body: bytes)]))
        let provenance = try StoreRuntimeBridge.Provenance(installation: .init(id: id.uuidString, generation: 0),
            entry: entry, projectDigest: StoreRuntimeBridge.projectDigest(entry: entry, files: project.files.map {
                .init(path: $0.path, body: $0.body)
            }), runtimeDigest: runtime)
        let sealed = try seal.issue(source: source, installationID: id, project: project,
            built: [.init(receipt: .init(provenance: provenance, artifactDigest: MacOSExtensionBuild.hash(bytes)), artifact: bytes)],
            capabilities: grants, buildArtifact: built, sign: { try key.signature(for: $0) })
        let admission = MacOSExtensionRunAdmission()
        let folder = try restart.map { try restartFolder($0, scratch: scratch, create: true) }
        if let folder { try key.publicKey.x963Representation.write(to: folder.appendingPathComponent("public-key"), options: .withoutOverwriting) }
        let anchor: any RaycastStoreRegistryAnchor
        if let folder { anchor = RestartAnchor(file: folder.appendingPathComponent("fixture-anchor")) }
        else { anchor = Anchor() }
        let registry = try RaycastStoreDiskRegistry(root: folder?.appendingPathComponent("registry") ?? scratch.appendingPathComponent(UUID().uuidString),
            trust: Trust(seal: seal, admission: admission), anchor: anchor)
        let staged = try await registry.prepare(bytes: sealed.bytes, expectedDigest: sealed.digest,
                                                source: source, grantedCapabilities: grants, installationID: id)
        let installed = try await registry.activate(staged)
        let command = installed.manifest.commands[0].id
        let artifact = try await registry.validate(installationID: id, generation: installed.generation,
                                                    commandID: command, capabilities: [])
        let context = RaycastStoreInstallCoordinator.RunContext(installation: installed, commandID: command,
                                                                 artifact: artifact, registry: registry)
        if let restart, let folder, let preferences {
            try await seedRestart(restart, folder: folder, preferences: preferences,
                                  context: context, admission: admission, profileID: id, seal: seal, driver: driver)
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b07-") {
            try await exerciseMenu(mode: viewMode, admission: admission, context: context, profileID: id, seal: seal, driver: driver)
            if viewMode == "view-production-b07-menu" || viewMode == "view-production-b07-countdown" {
                try await exerciseInstalledSampleTeardown(context, admission: admission, profileID: id, seal: seal, driver: driver)
            }
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b09-browser-") {
            typealias Session = MacOSReviewedViewSession
            let mailbox = Session.Mailbox()
            let allowed = viewMode.hasSuffix("-allowed")
            let doc = MacOSReviewedBrowserSession.Document(connection: UUID(), generation: UUID(),
                url: URL(string: "https://fixture.example/path")!)!
            let browser = MacOSReviewedBrowserSession { _, body in
                .init(document: doc, text: body ? "Synthetic page" : nil)
            }
            await browser.approve(doc)
            var sent = false
            var completed = false
            var calls = 0
            let presentation = Session.Presentation(mailbox: mailbox, desktopInteraction: { action, current in
                guard case .browserText(let options) = action else { return nil }
                calls += 1
                if !allowed { await browser.revoke() }
                return await browser.text(options, authorized: current)
            }) { frame, revision in
                if !sent, frame.markdown == "ready",
                   let item = frame.actions.first(where: { $0.title == "Read approved browser text" }) {
                    sent = mailbox.submit(.action(.action(item.id)), revision: revision)
                } else if frame.markdown == "browser-ok" || frame.markdown == "browser-denied" {
                    completed = frame.markdown == (allowed ? "browser-ok" : "browser-denied")
                    mailbox.submit(.finish, revision: revision)
                }
            }
            try await Session.$presentation.withValue(presentation) {
                try await admission.start(context, profileID: id, seal: seal, driver: driver)
            }
            guard completed, calls == 1 else { throw CocoaError(.fileReadCorruptFile) }
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b09-") {
            typealias Session = MacOSReviewedViewSession
            let mailbox = Session.Mailbox()
            let hasActive = !viewMode.hasSuffix("-denied")
            let hasVisible = viewMode.hasSuffix("-allowed")
            let hasWrite = viewMode.hasSuffix("-write")
            var calls = 0
            var completed = false
            var sent = 0
            var frames: [String] = []
            let presentation = Session.Presentation(mailbox: mailbox, desktopInteraction: { action, current in
                calls += 1
                guard current() else { return nil }
                switch action {
                case .query(let query, nil): return windowFixture(query, writable: hasWrite)
                case .setWindowBounds(let change):
                    guard hasWrite, change.id.uuidString == "00000000-0000-0000-0000-000000000001",
                          case .fullscreen = change.bounds else { return nil }
                    return Data("{}".utf8)
                default: return nil
                }
            }) { frame, revision in
                frames.append(frame.markdown)
                let title: String
                switch (sent, frame.markdown) {
                case (0, "initial"): return
                case (0, "ready"): title = "Read active"
                case (1, "ready"): return
                case (1, hasActive ? "active-ok" : "active-denied"): title = hasWrite ? "Write window" : "Read visible"
                case (2, hasActive ? "active-ok" : "active-denied"): return
                case (2, hasWrite ? "write-ok" : hasVisible ? "visible-ok" : "visible-denied"):
                    completed = true
                    mailbox.submit(.finish, revision: revision)
                    return
                default:
                    mailbox.submit(.finish, revision: revision)
                    return
                }
                guard let action = frame.actions.first(where: { $0.title == title }),
                      mailbox.submit(.action(.action(action.id)), revision: revision) else {
                    mailbox.submit(.finish, revision: revision)
                    return
                }
                sent += 1
            }
            try await Session.$presentation.withValue(presentation) {
                try await admission.start(context, profileID: id, seal: seal, driver: driver)
            }
            guard completed, calls == (hasActive ? ((hasVisible || hasWrite) ? 2 : 1) : 0) else {
                FileHandle.standardError.write(Data("Window frame states \(frames), host requests \(calls)\n".utf8))
                throw CocoaError(.fileReadCorruptFile)
            }
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b08-") {
            let mailbox = MacOSReviewedViewSession.Mailbox()
            let token = "/selection/00000000-0000-0000-0000-000000000001"
            let url = scratch.appendingPathComponent("test-selected")
            try Data("fixture".utf8).write(to: url)
            var selection = MacOSReviewedFileSelection()
            guard let reference = selection.replace(field: "fixture", picks: [url])?.first,
                  let read = selection.prepareRead(token: reference.token) else { throw CocoaError(.fileReadCorruptFile) }
            let mode = viewMode
            let denied = mode.hasSuffix("no-grant")
            var delivered = false
            var lastMarkdown = ""
            var pickerMatches = false
            var interactionCalls = 0
            let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox,
                prepareFileRead: { $0 == token ? read : nil }, resolveFile: { $0 == token ? url : nil },
                desktop: { action, selected, _ in delivered = action.kind == .reveal && selected == url },
                desktopInteraction: { action, current in
                    interactionCalls += 1
                    guard current() else { return nil }
                    try? await Task.sleep(for: .milliseconds(40))
                    guard current(), !Task.isCancelled else { return nil }
                    switch action {
                    case .clipboardHistory(2) where mode == "view-production-b08-history":
                        return Data(#"{"text":"fixture history"}"#.utf8)
                    case .clipboardHistory(2) where mode == "view-production-b08-history-file":
                        return try? JSONEncoder().encode(["file": token])
                    case .operation(let action) where action.kind == .reveal && action.target == token:
                        delivered = true
                        return Data("{}".utf8)
                    case .trash(let targets) where mode == "view-production-b08-trash":
                        return targets.count == 2 && targets.first == token ? Data(#"{"status":"success","moved":"2"}"#.utf8) : nil
                    case .operation(let action) where [.open, .openWith].contains(action.kind) && action.target == token:
                        return Data("{}".utf8)
                    case .operation(let action) where action.kind == .paste && action.text == "paste fixture":
                        return Data("{}".utf8)
                    case .trash where mode == "view-production-b08-trash-partial":
                        return Data(#"{"status":"incomplete","moved":"1"}"#.utf8)
                    default: return nil
                    }
                },
                desktopQuery: { query, _ in
                    query == .clipboard ? Data(#"{"text":"synthetic clipboard"}"#.utf8) : nil
                }) { frame, revision in
                    if revision == 0 {
                        let picker = frame.form?.fields.first?.filePicker
                        pickerMatches = denied ? picker == nil : picker?.files == false && picker?.directories == true && picker?.multiple == false
                        let labels = ["submit": "Submit", "forged": "Forged", "foreign": "Foreign", "read-file": "Read file",
                                      "history": "History", "history-file": "History file", "history-cancel": "History", "history-no-cap": "History",
                                      "trash": "Trash two", "trash-cancel": "Cancel trash", "trash-partial": "Partial trash",
                                      "open": "Open file", "open-with": "Open with", "paste": "Verified paste", "paste-failed": "Failed paste"]
                        let label = labels[String(mode.dropFirst("view-production-b08-".count))] ?? "Read"
                        if let action = frame.actions.first(where: { $0.title == label }) {
                            if label == "Submit" {
                                mailbox.submit(.action(.formSubmit(action.id, values: ["file": .tags([token])])), revision: revision)
                            } else { mailbox.submit(.action(.action(action.id)), revision: revision) }
                        } else { mailbox.submit(.finish, revision: revision) }
                    } else if !frame.markdown.isEmpty {
                        lastMarkdown = frame.markdown
                        mailbox.submit(.finish, revision: revision)
                    }
                }
            do {
                try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                    try await admission.start(context, profileID: id, seal: seal, driver: driver)
                }
            }
            let expected: String
            let expectedInteractions: Int
            switch String(mode.dropFirst("view-production-b08-".count)) {
            case "open": (expected, expectedInteractions) = ("opened", 1)
            case "open-with": (expected, expectedInteractions) = ("opened-with", 1)
            case "paste": (expected, expectedInteractions) = ("pasted-paste fixture", 1)
            case "paste-failed": (expected, expectedInteractions) = ("not-pasted", 1)
            case "history": (expected, expectedInteractions) = ("fixture history", 1)
            case "history-file": (expected, expectedInteractions) = ("history-reference", 1)
            case "trash": (expected, expectedInteractions) = ("confirmed-2", 1)
            case "history-cancel", "trash-cancel": (expected, expectedInteractions) = ("blocked", 1)
            case "history-no-cap", "forged", "foreign": (expected, expectedInteractions) = ("blocked", 0)
            case "trash-partial": (expected, expectedInteractions) = ("Trash moved 1 of 2 items", 1)
            case "submit": (expected, expectedInteractions) = ("1-true", 1)
            case "read-file": (expected, expectedInteractions) = ("fixture-102", 0)
            default: (expected, expectedInteractions) = (denied ? "denied" : "synthetic clipboard", 0)
            }
            guard interactionCalls == expectedInteractions else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
            guard pickerMatches, delivered == mode.hasSuffix("submit"), lastMarkdown == expected
            else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b06-form-state") {
            try await exerciseFormState(allowed: !viewMode.hasSuffix("denied"), admission: admission,
                                        context: context, profileID: id, seal: seal, driver: driver)
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b06-") {
            try await exerciseGridForm(denied: viewMode.hasSuffix("denied"), admission: admission,
                                       context: context, profileID: id, seal: seal, driver: driver)
            if viewMode == "view-production-b06-grid-form" {
                try await exerciseInstalledSampleTeardown(context, admission: admission, profileID: id, seal: seal, driver: driver)
            }
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b05-persist") {
            try await exerciseDropdownPersistence(allowed: viewMode == "view-production-b05-persist", admission: admission,
                                                  context: context, profileID: id, seal: seal, driver: driver)
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b05-") {
            try await exerciseList(mode: viewMode, admission: admission, context: context, profileID: id, seal: seal, driver: driver)
            if viewMode == "view-production-b05-list" || viewMode == "view-production-b05-chmod" {
                try await exerciseInstalledSampleTeardown(context, admission: admission, profileID: id, seal: seal, driver: driver)
            }
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b04-selected-sqlite-") {
            let allowed = viewMode.hasSuffix("-allowed")
            let revoked = viewMode.hasSuffix("-revoked")
            let mailbox = MacOSReviewedViewSession.Mailbox()
            let token = "/selection/00000000-0000-0000-0000-000000000001"
            let url = scratch.appendingPathComponent("batch-04-selected.sqlite")
            var selection = MacOSReviewedFileSelection()
            guard let reference = selection.replace(field: "db", picks: [url])?.first,
                  let read = selection.prepareSQLite(token: reference.token) else { throw CocoaError(.fileReadCorruptFile) }
            var done = false
            var probed = false
            var prepared = 0
            let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox, prepareSQLite: { candidate in
                guard candidate == token else { return nil }
                prepared += 1
                return read
            }, isSQLiteSelectionCurrent: { $0 == token && !revoked }) { snapshot, revision in
                let result = snapshot.markdown
                if result == "pending" { return }
                if result == "测试:0,128,255", allowed, !probed, let action = snapshot.actions.first {
                    probed = mailbox.submit(.action(.action(action.id)), revision: revision)
                    return
                }
                if result == "测试:0,128,255", probed { return }
                done = result == (allowed ? "rows-only" : "sqlite-denied")
                mailbox.submit(.finish, revision: revision)
            }
            try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                try await admission.start(context, profileID: id, seal: seal, driver: driver)
            }
            guard done, prepared == (allowed ? 4 : revoked ? 1 : 0) else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b04-stream-") {
            let allowed = viewMode.hasSuffix("-allowed")
            let mailbox = MacOSReviewedViewSession.Mailbox()
            var lastCount = 0
            var done = false
            var observed: [String] = []
            var latestRevision = 0
            let timeout = Task { @MainActor in
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { mailbox.submit(.finish, revision: latestRevision) }
            }
            defer { timeout.cancel() }
            let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox) { snapshot, revision in
                latestRevision = revision
                observed.append("\(revision):\(snapshot.markdown):\(snapshot.dataRequests?.map { $0.kind.rawValue } ?? [])")
                if snapshot.markdown == "stream-denied" {
                    done = !allowed
                    mailbox.submit(.finish, revision: revision)
                    return
                }
                guard allowed, snapshot.markdown != "pending" else { return }
                let items = snapshot.markdown.split(separator: ",").compactMap { Int($0) }
                guard items.count > lastCount else { return }
                guard items == Array(1...items.count), items.count.isMultiple(of: 8) else {
                    mailbox.submit(.finish, revision: revision)
                    return
                }
                lastCount = items.count
                if lastCount == 48 {
                    done = true
                    mailbox.submit(.finish, revision: revision)
                } else if let next = snapshot.actions.first {
                    mailbox.submit(.action(.action(next.id)), revision: revision)
                }
            }
            try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                try await admission.start(context, profileID: id, seal: seal, driver: driver)
            }
            guard done else {
                FileHandle.standardError.write(Data(observed.suffix(20).joined(separator: "\n").utf8))
                throw MacOSRestrictedNoViewDriver.Failure.rejected
            }
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b04-auth-") {
            let expected = viewMode.hasSuffix("-allowed") ? "auth" : "auth-denied"
            let mailbox = MacOSReviewedViewSession.Mailbox()
            var done = false
            var cacheWrites = 0
            let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox) { snapshot, revision in
                if snapshot.storageWrites.cache != nil { cacheWrites += 1 }
                if snapshot.markdown != "pending" {
                    done = snapshot.markdown == expected
                    mailbox.submit(.finish, revision: revision)
                }
            }
            try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                try await admission.start(context, profileID: id, seal: seal, driver: driver)
            }
            guard done, cacheWrites == 0 else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b04-write-") {
            let expected = viewMode.hasSuffix("-allowed") ? "write" : "write-denied"
            let mailbox = MacOSReviewedViewSession.Mailbox()
            var done = false
            let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox) { snapshot, revision in
                if snapshot.markdown == expected {
                    done = true
                    mailbox.submit(.finish, revision: revision)
                } else if snapshot.markdown != "pending" {
                    mailbox.submit(.finish, revision: revision)
                }
            }
            try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                try await admission.start(context, profileID: id, seal: seal, driver: driver)
            }
            guard done else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b04-data-") {
            try await exerciseDataAccess(mode: viewMode, admission: admission, context: context, profileID: id, seal: seal, driver: driver)
            return
        }
        if let viewMode, viewMode.hasPrefix("view-production-b04-") {
            try await exerciseBatch04(mode: viewMode, admission: admission, context: context, profileID: id, seal: seal, driver: driver)
            return
        }
        if let viewMode {
            var snapshots: [MacOSReviewedViewSession.Detail] = []
            let mailbox = MacOSReviewedViewSession.Mailbox()
            if viewMode == "view-production-no-presentation" {
                do {
                    try await admission.start(context, profileID: id, seal: seal, driver: driver)
                    throw CocoaError(.fileReadCorruptFile)
                } catch MacOSExtensionRunAdmission.Failure.unsupportedCommand {
                    return
                }
            }
            let presentation = MacOSReviewedViewSession.Presentation(mailbox: mailbox) { snapshot, revision in
                snapshots.append(snapshot)
                let items = snapshot.actions
                let selection: MacOSReviewedViewSession.Mailbox.Selection
                if viewMode.hasSuffix("legacy") || viewMode.hasSuffix("no-grant") || viewMode.contains("effects") {
                    selection = .finish
                } else if viewMode.hasSuffix("revoked") {
                    Task { _ = try await registry.setEnabled(installationID: id, expectedGeneration: installed.generation, enabled: false) }
                    return
                } else {
                    switch revision {
                    case 0:
                        if items.count == 3, let submenu = items.last {
                            selection = .action(.search(submenu.id, query: "sample"))
                        } else { selection = .finish }
                    case 1: selection = items.last?.children?.first.map { .action(.action($0.id)) } ?? .finish
                    case 2: selection = items.dropFirst().first.map { .action(.action($0.id)) } ?? .finish
                    case 3: selection = .action(.back)
                    case 4: selection = items.first.map { .action(.action($0.id)) } ?? .finish
                    case 5:
                        selection = .action(viewMode.hasSuffix("remembered") ? .rememberedChoice(true) :
                            viewMode.hasSuffix("decline") ? .dismiss : .confirm)
                    case 6: selection = snapshot.toast?.secondary.map { .action(.toastAction($0.id)) } ?? .finish
                    case 7: selection = snapshot.toast?.primary.map { .action(.toastAction($0.id)) } ?? .finish
                    default: selection = .finish
                    }
                }
                mailbox.submit(selection, revision: revision)
            }
            do {
                try await MacOSReviewedViewSession.$presentation.withValue(presentation) {
                    try await admission.start(context, profileID: id, seal: seal, driver: driver)
                }
            } catch MacOSExtensionRunAdmission.Failure.unsupportedCommand
                where viewMode.hasSuffix("no-grant") && snapshots.isEmpty { return }
            catch is CancellationError where viewMode.hasSuffix("revoked") && snapshots.count == 1 { return }
            if viewMode.hasSuffix("legacy"), snapshots.map(\.markdown) == ["legacy render"] { return }
            if viewMode.contains("effects"), snapshots.map(\.markdown) == ["view effects"] {
                guard snapshots[0].effects?.count ?? 0 == (viewMode == "view-production-effects" ? 5 : 0) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return
            }
            let choice = viewMode.hasSuffix("decline") ? "declined" : "accepted"
            guard snapshots.map(\.markdown) == ["ready", "ready", "selected:sample", "child", "returned", "returned", choice, "retried", "undone"],
                  snapshots[0].actions.first?.shortcut?.key == "g", snapshots[0].actions.last?.searchable == true,
                  snapshots[1].actions.last?.children?.first?.title == "sample", snapshots[3].depth == 1,
                  snapshots[4].depth == 0, snapshots[5].toast?.style == .animated,
                  snapshots[5].confirmation?.cancelTitle == "Decline", snapshots[5].confirmation?.destructive == true,
                  snapshots[5].confirmation?.rememberUserChoice == true, snapshots[5].confirmation?.icon != nil,
                  snapshots[6].allowsDesktopAction == (!viewMode.hasSuffix("remembered") && !viewMode.hasSuffix("decline")),
                  snapshots[6].confirmation == nil, snapshots[6].toast?.title == "Choice saved",
                  snapshots[6].toast?.style == .success, snapshots[7].toast?.style == .failure,
                  snapshots[7].toast?.message == "Retry failed", snapshots[8].toast == nil
            else {
                FileHandle.standardError.write(Data(String(describing: snapshots).utf8))
                throw CocoaError(.fileReadCorruptFile)
            }
            return
        }
        if withCapabilities {
            do {
                try await admission.start(context, profileID: id, seal: seal, driver: driver)
                throw CocoaError(.fileReadCorruptFile)
            } catch MacOSExtensionRunAdmission.Failure.preferencesRequired {}
            var changes = RaycastStorePreferenceChanges()
            changes.values[.init(scope: .extensionWide, name: "label")] = .set(.string("protected value"))
            try await registry.save(installationID: id, generation: installed.generation, changes: changes)
            try await admission.start(context, profileID: id, seal: seal, driver: driver)
            return
        }
        let run = Task { try await admission.start(context, profileID: id, seal: seal, driver: driver) }
        defer { run.cancel() }
        let deadline = ContinuousClock.now + .seconds(4)
        while !FileManager.default.fileExists(atPath: scratch.appendingPathComponent("disable").path) {
            guard ContinuousClock.now < deadline else { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(for: .milliseconds(10))
        }
        let disabled = try await registry.setEnabled(installationID: id, expectedGeneration: installed.generation, enabled: false)
        guard !disabled.enabled else { throw CocoaError(.fileReadCorruptFile) }
        do {
            try await run.value
            throw CocoaError(.fileReadCorruptFile)
        } catch is CancellationError {}
        _ = try await registry.setEnabled(installationID: id, expectedGeneration: disabled.generation, enabled: true)
        do {
            try await admission.start(context, profileID: id, seal: seal, driver: driver)
            throw CocoaError(.fileReadCorruptFile)
        } catch RaycastStoreDiskRegistry.Failure.stale {}
    }

}
