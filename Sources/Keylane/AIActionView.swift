import AppKit
import SwiftUI
import Combine
import KeylaneCore

enum AIActionLauncher {
    static let pageID = PageID(rawValue: "module-ai-action")
    static func page(model: Model) -> LauncherPage {
        let session = model.moduleAIAction
        let updates = Publishers.MergeMany([
            session.$invocationID.map { _ in () }.eraseToAnyPublisher(),
            session.$running.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            session.$preparing.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            session.$answer.map { $0.isEmpty }.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            session.$question.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 8_000 }.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            session.$title.removeDuplicates().map { _ in () }.eraseToAnyPublisher()
        ]).eraseToAnyPublisher()
        let menuActions: () -> [LauncherAction] = { [weak model] in
            var result = [LauncherAction(id: "copy-ai-action", title: "复制结果", icon: "doc.on.doc", enabled: !session.answer.isEmpty) {
                AIConversationHostActions.copyText(session.answer)
            }]
            result.append(.init(id: "continue-ai-action", title: "继续到 Quick AI", icon: "bubble.left.and.bubble.right",
                                enabled: session.canUseResult) { [weak model] in
                guard let context = session.continuationContext else { return }
                if model?.continueModuleAIAction?(context, session.answer) != true {
                    (NSApp.delegate as? Delegate)?.showLauncherFeedback("无法加入草稿：请等待附件处理完成，或缩小内容范围。", style: .failure)
                }
            })
            if let id = session.commandID, let destination = model?.launcherModules?.aiResultDestination(for: id) {
                result.append(.init(id: "ai-result-destination", title: destination.title, icon: "square.and.arrow.down", enabled: session.canUseResult) { [weak model] in
                    guard session.canUseResult, model?.launcherModules?.aiResultDestination(for: id) == destination else { return }
                    _ = model?.runCommand(destination.commandID, origin: .menu, arguments: [session.resultArgument])
                })
            }
            if session.running || session.preparing { result.append(.init(id: "stop-ai-action", title: "停止", icon: "stop.fill", perform: session.cancel)) }
            return result
        }
        return LauncherPage(id: pageID, placeholder: "", badge: ("AI", "sparkles"), contentPlacement: .form,
            content: { [weak model] in
                AnyView(LauncherCreationForm(back: { model?.goBackInLauncher() }, spacing: 16) {
                    Text(session.title).font(.headline)
                } fields: {
                    AIActionForm(session: session).padding(.horizontal, 26)
                })
            }, leave: session.clear,
            returnBindings: .init(primary: .command), actionSelectionID: { session.invocationID.uuidString },
            updates: updates, badgeTitle: { session.title },
            actionSnapshot: { .init(primary: .init(id: "ai-action-send", title: "发送给模型", icon: "paperplane", enabled: session.canSend) {
                if !SearchField.isComposing { session.send() }
            }, items: menuActions()) })
    }
}

struct AIActionForm: View {
    @ObservedObject var session: AIActionSession
    @FocusState private var questionFocused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if session.showsSourcePreview, let context = session.context {
                Text(context.title).font(.headline)
                ScrollView { Text(context.text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }.frame(height: 140)
            }
            if session.acceptsQuestion {
                TextField(session.questionPlaceholder, text: $session.question, axis: .vertical)
                    .lineLimit(2...5).focused($questionFocused).disabled(session.running || session.preparing)
                Text("问题过长时请缩短后重试。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("发送至 \(session.destination)").font(.caption).foregroundStyle(.secondary)
            Text("仅在发送后处理以上所选内容，结果不会自动修改原记录。").font(.caption).foregroundStyle(.secondary)
            AIActionResultView(session: session)
        }.task(id: session.acceptsQuestion && !session.preparing && !session.running) {
            questionFocused = session.acceptsQuestion && !session.preparing && !session.running
        }
    }
}
