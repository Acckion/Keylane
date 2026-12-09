import SwiftUI

/// Quiet placeholder for a newly opened recorder. Examples do not become drafts.
struct ShortcutRecorderExamples: View {
    static let contentHeight: CGFloat = 132

    private let examples = [
        (keys: ["⌃", "⌘", "A"], title: "组合快捷键"),
        (keys: ["R⌘", "R⌘"], title: "双击修饰键"),
    ]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var example = 0

    var body: some View {
        let item = examples[example]
        ZStack {
            VStack(spacing: 9) {
                Text("例如").font(.callout)
                Keycaps(keys: item.keys)
                    .scaleEffect(1.2)
                    .frame(height: 28)
                Text(item.title).font(.callout)
            }
            .id(example)
            .transition(.opacity)
        }
        .fontWeight(.medium)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: Self.contentHeight)
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2.6)) }
                catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                    example = (example + 1) % examples.count
                }
            }
        }
    }
}
