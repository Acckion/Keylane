import SwiftUI
import AppKit
import QuickLookUI

/// Results stay on the left; the preview and information on the right scroll independently.
struct ResultDetailPane<Preview: View, Information: View>: View {
    var scrollsPreview = true
    var previewAspectRatio: CGFloat? = nil
    var showsPreviewDivider = true
    @ViewBuilder let preview: (CGFloat) -> Preview
    @ViewBuilder let information: () -> Information

    var body: some View {
        GeometryReader { geometry in
            let contentHeight = max(0, geometry.size.height - VisualStyle.launcherTopInset
                                    - VisualStyle.launcherBottomInset - (showsPreviewDivider ? 1 : 0))
            VStack(spacing: 0) {
                previewRegion(width: geometry.size.width, maximumHeight: contentHeight * 0.6)
                    .layoutPriority(1)
                if showsPreviewDivider { Divider() }
                ScrollView {
                    VStack(alignment: .leading, spacing: 18, content: information)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, previewAspectRatio == nil ? 18 : VisualStyle.launcherEdgeInset)
                        .padding(.vertical, previewAspectRatio == nil ? 18 : 0)
                }
                .launcherScrollInsets(top: false)
            }
        }
    }

    @ViewBuilder private func previewRegion(width: CGFloat, maximumHeight: CGFloat) -> some View {
        if let aspectRatio = previewAspectRatio {
            let topPadding: CGFloat = 5
            let bottomPadding: CGFloat = 8
            let width = max(0, width - 2 * VisualStyle.launcherEdgeInset)
            let height = min(width / aspectRatio, max(0, maximumHeight - topPadding - bottomPadding))
            preview(height)
                .frame(width: min(width, height * aspectRatio), height: height)
                .frame(maxWidth: .infinity)
                .padding(.top, VisualStyle.launcherTopInset + topPadding)
                .padding(.bottom, bottomPadding)
        } else {
            let padding: CGFloat = 18
            let content = preview(max(0, maximumHeight - 2 * padding))
                .frame(maxWidth: .infinity)
                .padding(padding)
            if scrollsPreview {
                PreviewHeightLimit(maximumHeight: VisualStyle.launcherTopInset + maximumHeight) {
                    ViewThatFits(in: .vertical) {
                        content.fixedSize(horizontal: false, vertical: true)
                            .padding(.top, VisualStyle.launcherTopInset)
                        ScrollView { content }
                            .launcherScrollInsets(bottom: false)
                    }
                }
            } else {
                // Quick Look owns scrolling within the supplied preview height.
                content
                    .frame(maxHeight: maximumHeight, alignment: .top)
                    .padding(.top, VisualStyle.launcherTopInset)
                    .clipped()
            }
        }
    }
}

private struct PreviewHeightLimit: Layout {
    let maximumHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let content = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: content.width, height: min(content.height, maximumHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct DetailInformationValue: Identifiable {
    let title: String
    let value: String
    var icon: NSImage? = nil
    var id: String { title }
}

struct DetailInformationSection: View {
    let rows: [DetailInformationValue]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("信息").font(VisualStyle.sectionText).foregroundStyle(.secondary).padding(.horizontal, 9)
            DetailInformationRows(rows: rows)
        }
    }
}

/// The host owns labels and layout. The caller owns any image, link or other interactive value.
struct DetailPropertyRow<Value: View>: View {
    enum Arrangement { case inline, stacked }
    let title: String?
    let arrangement: Arrangement
    @ViewBuilder let value: () -> Value

    var body: some View {
        Group {
            switch arrangement {
            case .inline:
                HStack(alignment: .top, spacing: 12) {
                    if let title { Text(title).foregroundStyle(.secondary) }
                    Spacer(minLength: 8)
                    value()
                }
            case .stacked:
                VStack(alignment: .leading, spacing: 5) {
                    if let title { Text(title).font(VisualStyle.sectionText).foregroundStyle(.secondary) }
                    value()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct DetailInformationRows: View {
    let rows: [DetailInformationValue]
    var verticalPadding: CGFloat = 9

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                DetailPropertyRow(title: row.title, arrangement: .inline) {
                    if let icon = row.icon { Image(nsImage: icon).resizable().scaledToFit().frame(width: 15, height: 15) }
                    Text(row.value).multilineTextAlignment(.trailing).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(row.value)
                }.font(.system(size: 12)).padding(.horizontal, 9).padding(.vertical, verticalPadding)
                    .background(index.isMultiple(of: 2) ? Color.primary.opacity(0.035) : .clear, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}

/// Both modules share the inline preview routing and missing-file fallback.
struct ResultFilePreview: View {
    let urls: [URL]
    let singleFileMetadata: FilePreviewMetadata?
    var body: some View {
        if urls.count == 1, let url = urls.first {
            if let metadata = singleFileMetadata, metadata.url == url {
                if !metadata.available {
                    ContentUnavailableView("原文件不可用", systemImage: "doc.badge.ellipsis", description: Text("文件可能已移动、删除，或需要重新授权。"))
                } else if InlineTextPreview.usesSystemPreview(url, isDirectory: metadata.isDirectory) {
                    EmbeddedFilePreview(url: url)
                } else {
                    InlineTextPreviewSurface(url: url)
                }
            } else {
                ProgressView().controlSize(.small)
            }
        } else if urls.count > 1 {
            ZStack {
                ForEach((0..<min(urls.count, 3)).reversed(), id: \.self) { index in
                    Image(nsImage: NSWorkspace.shared.icon(forFile: urls[index].path))
                        .resizable().scaledToFit().frame(width: 156, height: 180)
                        .rotationEffect(.degrees(Double(index) * 4))
                        .offset(x: CGFloat(index) * 5, y: -CGFloat(index) * 4)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("\(urls.count)个文件")
        }
    }
}

private struct InlineTextPreviewSurface: View {
    let url: URL
    @State private var loaded: (URL, InlineTextPreview.Excerpt?)?

    var body: some View {
        Group {
            if let loaded, loaded.0 == url {
                if let excerpt = loaded.1 {
                    ScrollView([.vertical, .horizontal]) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: excerpt.text.isEmpty ? "空文件" : excerpt.text)
                                .font(.system(size: 12, design: .monospaced))
                                .fixedSize(horizontal: true, vertical: true)
                            if excerpt.truncated { Text("仅显示文件开头").font(.caption).foregroundStyle(.secondary) }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    ContentUnavailableView("无法内嵌预览", systemImage: "doc",
                                           description: Text("可使用“快速查看”打开完整预览。"))
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: url) {
            let requested = url
            let reader = Task.detached(priority: .utility) {
                InlineTextPreview.read(requested, cancelled: { Task.isCancelled })
            }
            let excerpt = await withTaskCancellationHandler { await reader.value } onCancel: { reader.cancel() }
            guard !Task.isCancelled else { return }
            loaded = (requested, excerpt)
        }
    }
}

private struct EmbeddedFilePreview: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .compact)!
        view.autostarts = false
        view.shouldCloseWithWindow = false
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? NSURL) != url as NSURL { view.previewItem = url as NSURL }
    }
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        // The launcher panel is reused and can be hidden without closing.
        view.previewItem = nil
        view.close()
    }
}

struct FilePreviewMetadata: Sendable {
    let url: URL
    let isDirectory: Bool
    let available: Bool
    let type: String?
    let size: Int?
    let modified: Date?
    static func read(_ url: URL) -> Self {
        let values = try? url.resourceValues(forKeys: [.fileResourceTypeKey, .localizedTypeDescriptionKey, .fileSizeKey, .contentModificationDateKey])
        let kind = values?.fileResourceType
        let available = kind == nil || kind == .symbolicLink ? FileManager.default.fileExists(atPath: url.path) : true
        return Self(url: url, isDirectory: kind == .directory, available: available, type: values?.localizedTypeDescription, size: values?.fileSize, modified: values?.contentModificationDate)
    }
}
