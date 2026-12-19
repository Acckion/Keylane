import Foundation
import KeylaneBootstrapWire
import OSLog

package enum MacOSNoViewCapabilities {
    package typealias Presenter = @MainActor @Sendable (Presentation) -> Void
    static let preferences = "preferences.read"
    static let selectedPreferences = "preferences.selection.read"
    static let secretPreferences = "preferences.secrets.read"
    static let sqlite = "data.sqlite.read"
    static let toast = "feedback.toast"
    static let liveToast = "feedback.toast.live"
    static let timers = "runtime.short-timers"
    static let clipboard = "clipboard.write"
    static let closeWindow = "navigation.close"
    static let clearSearch = "navigation.clearSearch"
    static let popToRoot = "navigation.popToRoot"
    static let openPreferences = "preferences.open"
    static let diagnostics = "diagnostics.capture"
    static let processIdentity = "runtime.process.identity"
    static let osProfile = "runtime.os.profile"
    static let osCPU = "runtime.os.cpu"
    static let osInterfaces = "runtime.os.interfaces"
    static let osMetrics = "runtime.os.metrics"
    static let commandLaunch = "command.launch"
    static let commandMetadata = "command.metadata"
    static let lifecycle: Set<String> = [commandLaunch, commandMetadata]
    static let navigation: Set<String> = [closeWindow, clearSearch, popToRoot]
    @TaskLocal package static var navigationCommitted = false
    @TaskLocal package static var allowsNavigation: (@MainActor @Sendable () -> Bool)?
    package struct DisplayPreferences: Sendable {
        package enum Appearance: String, Sendable { case light, dark }
        package enum TextSize: String, Sendable { case medium, large }
        let appearance: Appearance
        let textSize: TextSize

        package init(appearance: Appearance, textSize: TextSize) {
            self.appearance = appearance
            self.textSize = textSize
        }
    }

    @TaskLocal package static var displayPreferences: DisplayPreferences?
    package typealias Desktop = @MainActor @Sendable (MacOSReviewedDesktopAction.Interaction, @escaping @Sendable () -> Bool) async -> Data?
    @TaskLocal package static var desktop: Desktop?
    #if KEYLANE_LOCAL_STORE_TEST
    static let signIn: Set<String> = ["oauth.authorize"]
    #else
    static let signIn: Set<String> = []
    #endif
    static let supported = signIn.union(navigation).union(lifecycle).union(MacOSReviewedDesktopAction.Interaction.noViewCapabilities).union([preferences, selectedPreferences, secretPreferences, toast, liveToast, timers, clipboard, openPreferences, diagnostics, osMetrics, osProfile, osCPU, osInterfaces, processIdentity, MacOSReviewedRaycastAssets.capability, MacOSReviewedRaycastAssets.supportCapability, MacOSReviewedRaycastCache.capability,
                                             MacOSReviewedRaycastLocalStorage.capability, sqlite])

    struct Request: Encodable {
        let cacheSnapshot: String?
        let localStorageSnapshot: String?
        let source: String
        let environment: [String: String]
        let arguments: [String: String]
        let preferences: [String: StoreGuestLaunchContext.OrdinaryPreference]
        let preferenceFields: [RaycastExtensionManifest.Field]
        let packagedAssets: [String: Data]?
        var sqlite: Bool? = nil
        let supportFiles: [String: Data]?
        var supportMetadata: [String: SupportFileAttributes]? = nil
        let toast: Bool
        var shortTimers: Bool? = nil
        var timerWindowSeconds: Int? = nil
        var liveToast: Bool? = nil
        let clipboard: Bool
        let closeWindow: Bool
        let clearSearch: Bool
        let popToRoot: Bool
        let openPreferences: Bool
        let diagnostics: Bool
        var processIdentity: Bool? = nil
        var osProfile: Bool? = nil
        var osCPU: Bool? = nil
        var osInterfaces: Bool? = nil
        var osMetrics: Bool? = nil
        var invocation: MacOSReviewedCommandLifecycle.Input? = nil
        var commandLaunch: Bool? = nil
        var commandMetadata: Bool? = nil
        var desktopGrants: [String]? = nil
    }

    struct Response: Decodable {
        let effects: [Effect]
        let cache: Data?
        let localStorage: Data?
        let diagnostics: [Diagnostic]?
        let supportFiles: Data?
        let supportMetadata: [String: SupportFileAttributes]?

        init(effects: [Effect], cache: Data? = nil, localStorage: Data? = nil, diagnostics: [Diagnostic]? = nil, supportFiles: Data? = nil,
             supportMetadata: [String: SupportFileAttributes]? = nil) {
            self.effects = effects
            self.cache = cache
            self.localStorage = localStorage
            self.diagnostics = diagnostics
            self.supportFiles = supportFiles
            self.supportMetadata = supportMetadata
        }
    }

    package struct Diagnostic: Codable, Equatable, Sendable {
        package enum Category: String, Codable, Sendable {
            case undefined, boolean, number, string, bigint, symbol, object, function
        }
        package let exceptionCategory: Category?
        package let peakResidentBytes: UInt64?
        package let residentBytes: UInt64?

        func validate() throws {
            guard (exceptionCategory != nil) != (peakResidentBytes != nil),
                  peakResidentBytes.map({ $0 > 0 && $0 <= (1 << 40) }) ?? true,
                  residentBytes.map({ current in peakResidentBytes.map { current > 0 && current <= $0 } ?? false }) ?? true else {
                throw MacOSRestrictedNoViewDriver.Failure.rejected
            }
        }

        func log() {
            let log = Logger(subsystem: "org.keylane.launcher", category: "ExtensionDiagnostics")
            if let exceptionCategory {
                log.debug("Extension exception category: \(exceptionCategory.rawValue, privacy: .public)")
            } else if let peakResidentBytes {
                log.debug("Extension peak resident bytes: \(peakResidentBytes, privacy: .public)")
            }
        }
    }

    struct Effect: Decodable, Equatable, Sendable {
        enum Kind: String, Decodable, Sendable { case celebrate, playAsset, desktop, toast, copy, close, clearSearch, popToRoot, openPreferences, launchCommand, commandMetadata }
        let kind: Kind
        let value: String
    }

    package enum CloseBehavior: String, Sendable {
        case `default`, immediate, suspended
    }

    // Synthesized by the native host, never decoded from a guest Toast.
    package struct FeedbackSettingsLink: Equatable, Sendable {
        package let installationID: UUID
        package let generation: UInt64
        package let commandID: String

        static func reviewed(commandID: String, installation: StoreRuntimeBridge.Installation,
                             grants: Set<String>, invocation: MacOSReviewedCommandLifecycle.Input) -> Self? {
            guard commandID == MacOSReviewedCustomDice.commandID,
                  grants == MacOSReviewedCustomDice.entry.capabilities,
                  invocation.type == .userInitiated, !invocation.forwarded,
                  let id = UUID(uuidString: installation.id) else { return nil }
            return .init(installationID: id, generation: installation.generation, commandID: commandID)
        }

        package func isCurrent(in registry: RaycastStoreDiskRegistry) async -> Bool {
            (try? await registry.validate(installationID: installationID, generation: generation, commandID: commandID,
                                          capabilities: MacOSReviewedCustomDice.entry.capabilities)) != nil
        }
    }

    package enum Presentation: Sendable {
        case celebrate
        case playAsset(Data)
        case toast(RaycastStoreToastState.Presentation)
        case interactiveToast(UUID, RaycastStoreToastState.Presentation, String?, String?, @MainActor @Sendable (Int) -> Void)
        case liveToast(UUID, RaycastStoreToastState.Presentation?, starts: Bool)
        case finishLiveToast(UUID, keepFinal: Bool, settings: FeedbackSettingsLink? = nil)
        case copy(String)
        case desktop(MacOSReviewedDesktopAction)
        case launchCommand(installationID: String, generation: UInt64, source: String, launch: MacOSReviewedCommandLifecycle.Launch)
        case commandMetadata(installationID: String, generation: UInt64, commandID: String, metadata: MacOSReviewedCommandLifecycle.Metadata)
        case closeWindow(clearSearch: Bool, behavior: CloseBehavior)
        case clearSearch(forceScrollToTop: Bool)
        case popToRoot(clearSearch: Bool)
        case diagnostics(installationID: String, generation: UInt64, samples: [Diagnostic])
        case openPreferences(installationID: String, generation: UInt64, commandID: String?)
    }

    static func packagedWave(_ name: String, assets: [String: Data]?) -> Data? {
        guard name.utf8.count <= 255, name.lowercased().hasSuffix(".wav"), !name.contains("/"), !name.contains("\\"),
              let bytes = assets?["/assets/" + name], (44...4_194_304).contains(bytes.count),
              bytes.starts(with: "RIFF".utf8), bytes.dropFirst(8).starts(with: "WAVE".utf8) else { return nil }
        return bytes
    }

    static func validate(_ response: Response, ticket: StoreGuestRunTicket) throws -> ([Presentation], Set<String>) {
        guard response.effects.count <= 8 else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
        var toastState = RaycastStoreToastState()
        var needed: Set<String> = []
        var presentations: [Presentation] = []
        var pendingToastIndex: Int?
        for effect in response.effects {
            switch effect.kind {
            case .celebrate, .playAsset:
                #if KEYLANE_LOCAL_STORE_TEST
                guard ticket.launchContext.isLocalTrialCommand, ticket.launchContext.invocation.type == .userInitiated,
                      !ticket.launchContext.invocation.forwarded else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
                needed.insert(toast)
                if effect.kind == .celebrate {
                    guard effect.value.isEmpty else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
                    presentations.append(.celebrate)
                } else {
                    needed.insert(MacOSReviewedRaycastAssets.capability)
                    guard let sound = packagedWave(effect.value, assets: ticket.launchContext.installationAssets)
                    else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
                    presentations.append(.playAsset(sound))
                }
                #else
                throw MacOSRestrictedNoViewDriver.Failure.rejected
                #endif
            case .toast:
                needed.insert(toast)
                if let index = pendingToastIndex {
                    presentations.remove(at: index)
                    pendingToastIndex = nil
                }
                let object = try JSONSerialization.jsonObject(with: Data(effect.value.utf8)) as? [String: Any]
                if object?["operation"] as? String == "hide" {
                    try toastState.withdraw(effect.value, from: ticket.id)
                } else {
                    pendingToastIndex = presentations.count
                    presentations.append(.toast(try toastState.apply(effect.value, from: ticket.id)))
                }
            case .close:
                needed.insert(closeWindow)
                let fields = effect.value.split(separator: ":", omittingEmptySubsequences: false)
                guard let flag = fields.last, flag == "true" || flag == "false" else {
                    throw MacOSRestrictedNoViewDriver.Failure.rejected
                }
                if fields.count == 1 {
                    presentations.append(.closeWindow(clearSearch: flag == "true", behavior: .default))
                } else {
                    guard fields.count == 2, let behavior = CloseBehavior(rawValue: String(fields[0])),
                          behavior != .default else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
                    presentations.append(.closeWindow(clearSearch: flag == "true", behavior: behavior))
                }
            case .clearSearch, .popToRoot:
                guard effect.value == "true" || effect.value == "false" else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
                let flag = effect.value == "true"
                if effect.kind == .clearSearch {
                    needed.insert(clearSearch)
                    presentations.append(.clearSearch(forceScrollToTop: flag))
                    continue
                }
                needed.insert(popToRoot)
                presentations.append(.popToRoot(clearSearch: flag))
            case .openPreferences:
                guard effect.value == "extension" || effect.value == "command" else {
                    throw MacOSRestrictedNoViewDriver.Failure.rejected
                }
                needed.insert(openPreferences)
                presentations.append(.openPreferences(installationID: ticket.installation.id, generation: ticket.installation.generation,
                    commandID: effect.value == "command" ? ticket.commandID : nil))
            case .launchCommand:
                let prefix = ticket.commandID.split(separator: "/").dropLast().joined(separator: "/") + "/"
                guard effect.value.utf8.count <= 8192, !presentations.contains(where: { if case .launchCommand = $0 { true } else { false } }),
                      let decoded = try? JSONDecoder().decode(MacOSReviewedCommandLifecycle.Launch.self, from: Data(effect.value.utf8)),
                      let launch = decoded.forwarding(from: ticket.commandID, invocation: ticket.launchContext.invocation,
                                                      trial: ticket.launchContext.isLocalTrialCommand),
                      launch.valid, launch.extensionName != nil ? ticket.launchContext.isLocalTrialCommand :
                        (ticket.launchContext.destinations.contains(prefix + launch.command) && prefix + launch.command != ticket.commandID) else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
                needed.insert(commandLaunch)
                presentations.append(.launchCommand(installationID: ticket.installation.id, generation: ticket.installation.generation,
                                                     source: ticket.commandID, launch: launch))
            case .commandMetadata:
                guard effect.value.utf8.count <= 2048,
                      let metadata = try? JSONDecoder().decode(MacOSReviewedCommandLifecycle.Metadata.self, from: Data(effect.value.utf8)),
                      metadata.valid else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
                needed.insert(commandMetadata)
                presentations.append(.commandMetadata(installationID: ticket.installation.id, generation: ticket.installation.generation, commandID: ticket.commandID, metadata: metadata))
            case .desktop:
                guard ticket.launchContext.mode == .view, effect.value.utf8.count <= 16 * 1024,
                      let action = try? JSONDecoder().decode(MacOSReviewedDesktopAction.self, from: Data(effect.value.utf8)),
                      action.valid else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
                needed.insert(action.capability)
                presentations.append(.desktop(action))
            case .copy:
                needed.insert(clipboard)
                guard !MacOSClipboardTextTransform.applies(to: ticket.capabilities),
                      !effect.value.isEmpty, effect.value.utf8.count <= 4096, !effect.value.contains("\0") else {
                    throw MacOSRestrictedNoViewDriver.Failure.rejected
                }
                presentations.append(.copy(effect.value))
            }
        }
        guard needed.isSubset(of: ticket.capabilities),
              ticket.launchContext.invocation.type != .background || needed.isSubset(of: [commandMetadata]) else { throw MacOSRestrictedNoViewDriver.Failure.rejected }
        return (presentations, needed)
    }
}
