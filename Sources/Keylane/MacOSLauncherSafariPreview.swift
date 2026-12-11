import AppKit
import SwiftUI
import Combine
import KeylaneCore

/// First-party, preview-package-only sample. It does not enroll a store
/// extension, run guest code, read on page entry, or forward the snapshot.
@MainActor
final class MacOSLauncherSafariPreview: ObservableObject {
    private static let moduleID = ModuleID(rawValue: "keylane.safari-preview")
    private static let commandID = CommandID(rawValue: "safari-preview-current-tab")
    private static let pageID = PageID(rawValue: "keylane.safari-preview.detail")

    private enum State {
        case idle, waiting, text(String), failure(String)
    }
    @Published private var state = State.idle
    private weak var model: Model?
    private var visit: UUID?
    private var consent: MacOSLauncherSafariConsent?
    private var readTask: Task<Void, Never>?

    private init(model: Model) { self.model = model }

    nonisolated static func make(model: Model) -> [LauncherModule] {
        // Model's legacy registry construction is not actor-annotated. Only
        // compose this native page from the Launcher UI thread.
        guard Thread.isMainThread else { return [] }
        return MainActor.assumeIsolated { makePreview(model: model) }
    }

    private static func makePreview(model: Model) -> [LauncherModule] {
        guard MacOSLauncherSafariConsent.isAvailable else { return [] }
        let preview = Self(model: model)
        let command = LauncherModule.Command(declaration: .init(
            id: commandID, title: "预览 Safari 当前标签页",
            detail: "仅在批准后读取一次纯文本", symbol: "safari",
            keywords: ["Safari", "Browser", "标签页", "纯文本"], destination: .action
        ), execute: { [weak model] origin in model?.openPage(pageID, origin: origin) })
        return [.init(id: moduleID, origin: .application, title: "Safari 预览", symbol: "safari",
                      commands: [command], pages: [preview.page])]
    }

    private var page: LauncherPage {
        LauncherPage(id: Self.pageID, placeholder: "", badge: ("Safari 预览", "safari"),
            contentPlacement: .readingDetail, content: { AnyView(self.content) },
            leave: stop, parent: .root, returnBindings: .init(primary: .plain),
            updates: objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            headerInput: .none, actionSnapshot: {
                let read = LauncherAction(id: "safari-preview-approve", title: "请求读取", icon: "text.page",
                                          enabled: self.readTask == nil && self.visit != nil, perform: self.begin)
                return .init(primary: read, items: [read], showsEmptyMenu: true)
            }, startSession: { [self] owner in
                self.stop()
                let token = UUID()
                self.visit = token
                owner.onEnd { [weak self] in
                    guard self?.visit == token else { return }
                    self?.stop()
                }
            })
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Safari 当前标签页").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            switch state {
            case .idle: Text("请先请求读取，再到 Safari 扩展批准当前标签页。页面文字仅在本次预览中显示。").foregroundStyle(.secondary)
            case .waiting: Text("正在等待 Safari 授权…").foregroundStyle(.secondary)
            case .text(let text):
                Text(verbatim: text.isEmpty ? "当前标签页没有可显示的文字。" : text)
            case .failure(let message): Text(verbatim: message).foregroundStyle(.secondary)
            }
        }
    }

    private func begin() {
        guard readTask == nil, let visit, model?.pageID == Self.pageID,
              let window = (NSApp.delegate as? Delegate)?.window, window.isVisible,
              let consent = MacOSLauncherSafariConsent() else { return }
        self.consent = consent
        state = .waiting
        readTask = Task { @MainActor [weak self, window] in
            defer { consent.retire() }
            let current: @MainActor () -> Bool = { [weak self] in
                !Task.isCancelled && self?.visit == visit && self?.model?.pageID == Self.pageID && window.isVisible
            }
            let pairing = await consent.pair(in: window, current: current)
            guard let self, current() else { return }
            let result: State
            switch pairing {
            case .paired(let session):
                let text = await consent.readPreview(from: session)
                result = text.map(State.text) ?? .failure("标签页已变化或授权已失效，请重新请求。")
            case .unavailable:
                result = .failure("Safari 连接未启动，请检查系统的登录项与后台项目。")
            case .expired: result = .failure("未收到 Safari 批准，请重新请求。")
            case .cancelled: result = .idle
            }
            guard current() else { return }
            self.consent = nil
            self.readTask = nil
            self.state = result
        }
    }

    private func stop() {
        visit = nil
        readTask?.cancel()
        readTask = nil
        consent?.retire()
        consent = nil
        state = .idle
    }
}
