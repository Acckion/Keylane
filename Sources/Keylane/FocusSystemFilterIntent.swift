import AppIntents
import AppKit
import KeylaneCore
import OSLog

struct FocusCategoryEntity: AppEntity {
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "专注分类")
    static var defaultQuery = FocusCategoryEntityQuery()
    var id: String
    var name: String
    var displayRepresentation: DisplayRepresentation { .init(title: "\(name)") }
    init(_ category: FocusCategory) { id = category.id.uuidString; name = category.name }
}
struct FocusCategoryEntityQuery: EntityStringQuery {
    private func all() throws -> [FocusCategoryEntity] {
        let stored = try FocusStore(url: FocusStore.defaultURL).load()
        return (stored.categories + FocusCategory.builtIn).map(FocusCategoryEntity.init)
    }
    func entities(for identifiers: [String]) async throws -> [FocusCategoryEntity] {
        let available = try all()
        return try identifiers.map { identifier in
            guard let item = available.first(where: { $0.id.caseInsensitiveCompare(identifier) == .orderedSame }) else {
                throw FocusSystemFilterError.missingCategory
            }
            return item
        }
    }
    func suggestedEntities() async throws -> [FocusCategoryEntity] { try all() }
    func entities(matching string: String) async throws -> [FocusCategoryEntity] {
        try all().filter { string.isEmpty || $0.name.localizedCaseInsensitiveContains(string) }
    }
}
enum FocusFilterMode: String, AppEnum {
    case block, allow
    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "专注模式")
    static var caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .block: "屏蔽应用与网站", .allow: "允许应用与网站"
    ]
}

/// Stable type and parameter names are part of the system-saved filter identity.
struct KeylaneFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "管理专注会话"
    static var description: IntentDescription = "选择分类后，系统专注模式开启时自动运行，关闭时结束自动会话。手动会话优先。请先在 Keylane 中启用专注并完成权限授权。"
    @Parameter(title: "专注分类") var categories: [FocusCategoryEntity]?
    @Parameter(title: "模式", default: .block) var mode: FocusFilterMode
    @Parameter(title: "目标") var goal: String?
    var displayRepresentation: DisplayRepresentation {
        let names = categories?.map(\.name).joined(separator: "、") ?? "未选择分类"
        return .init(title: "Keylane 专注", subtitle: "\(mode == .block ? "屏蔽" : "允许")：\(names)")
    }
    func request() throws -> FocusSystemFilter {
        let ids = try (categories ?? []).map { value -> UUID in
            guard let id = UUID(uuidString: value.id) else { throw FocusSystemFilterError.missingCategory }
            return id
        }
        return .init(categories: ids, mode: mode == .block ? .block : .allow, goal: goal)
    }
    @MainActor func perform() async throws -> some IntentResult {
        try FocusFilterRuntime.deliver(request())
        return .result()
    }
}

/// The main app stays resident as a launcher. Reconcile once at startup as well
/// as receiving OS deliveries, including when no launcher window is visible.
enum FocusFilterRuntime {
    private static weak var controller: FocusController?
    private static var refreshState = FocusFilterRefreshState()
    private static var lookupGate = FocusFilterLookupGate()
    private static var refreshTask: Task<Void, Never>?
    private static var activation: NSObjectProtocol?
    private static let logger = Logger(subsystem: "org.keylane.launcher", category: "focus-filter")

    static func attach(_ value: FocusController) {
        detach(); controller = value
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                            object: nil, queue: .main) { _ in refresh(.activation) }
        refresh(.recovery)
    }

    static func detach() {
        permissionUnavailable()
        controller = nil
        if let activation { NotificationCenter.default.removeObserver(activation) }; activation = nil
    }

    static func permissionUnavailable() {
        refreshState.reset(); lookupGate.invalidate(); refreshTask?.cancel()
    }

    static func deliver(_ request: FocusSystemFilter) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        guard let controller else { throw FocusSystemFilterError.unavailable }
        let ticket = refreshState.begin(recovering: false)
        lookupGate.receivedDelivery(at: ProcessInfo.processInfo.systemUptime)
        refreshTask?.cancel()
        try controller.applySystemFilter(request, recovering: refreshState.recovering)
        refreshState.complete(ticket)
    }

    static func refresh(_ trigger: FocusFilterLookupGate.Trigger) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard controller?.permission.available == true else { return }
        let started = ProcessInfo.processInfo.systemUptime
        let admission = lookupGate.request(trigger, at: started)
        guard admission != .ignored else { return }
        // A fresh recovery or permission notification supersedes an older
        // result, but waits for its OS call to return before starting another.
        let ticket = refreshState.begin(recovering: trigger == .recovery)
        if admission == .queued { refreshTask?.cancel(); return }
        refreshTask = Task { @MainActor in
            var outcome = "superseded"
            defer {
                let milliseconds = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
                logger.info("lookup reason=\(trigger.rawValue, privacy: .public) outcome=\(outcome, privacy: .public) elapsed_ms=\(milliseconds)")
                refreshTask = nil
                if let pending = lookupGate.finish() { refresh(pending) }
            }
            do {
                guard !Task.isCancelled else { return }
                let request: FocusSystemFilter
                do { request = try await KeylaneFocusFilter.current.request() }
                catch SetFocusFilterIntentError.notFound { request = .init() }
                guard !Task.isCancelled, refreshState.isCurrent(ticket),
                      let controller, controller.permission.available else { return }
                do {
                    try controller.applySystemFilter(request, recovering: refreshState.recovering)
                    refreshState.complete(ticket)
                    outcome = "applied"
                } catch {
                    outcome = "apply_failed"
                    controller.message = error.localizedDescription
                }
            } catch {
                // A transient lookup failure is not a reset notification.
                guard !Task.isCancelled, refreshState.isCurrent(ticket) else { return }
                outcome = "lookup_failed"
                controller?.message = "无法读取系统专注过滤条件：" + error.localizedDescription
            }
        }
    }
}
