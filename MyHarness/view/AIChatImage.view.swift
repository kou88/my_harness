import SwiftUI

struct AIChatImage: View {
    let embed: AIMarkdownContent.ImageEmbed
    @AppStorage(AIChatImageLoader.automaticLoadingKey) private var autoLoad = true
    @State private var thumbnail: UIImage?
    @State private var showingViewer = false
    @State private var failed = false
    @State private var attempts = 0
    @State private var visible = false

    private var host: String? {
        if case .remote(let url) = embed.source { return url.host() }
        return nil
    }

    private var caption: String { embed.alt.isEmpty ? "画像" : embed.alt }
    private var shouldLoad: Bool { host == nil || autoLoad || attempts > 0 }

    var body: some View {
        if #available(iOS 18, *) {
            content.onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        } else {
            content.onAppear { visible = true }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let thumbnail {
                Button { showingViewer = true } label: {
                    Image(uiImage: thumbnail)
                        .resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 320, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(caption)
                .accessibilityHint("画像を拡大します")
                .fullScreenCover(isPresented: $showingViewer) {
                    ZoomableImageViewer(image: thumbnail, accessibilityLabel: caption)
                }
            } else if !shouldLoad || failed {
                Button {
                    failed = false
                    attempts += 1
                } label: {
                    Label(failed ? "画像を再読み込み" : "画像を表示", systemImage: failed ? "arrow.clockwise" : "photo")
                        .frame(minHeight: 44)
                }
                .buttonStyle(.bordered)
            } else {
                ProgressView("画像を読み込み中").font(.caption).frame(minHeight: 60)
            }
            if !embed.alt.isEmpty { Text(verbatim: embed.alt).font(.caption) }
            if let host { Text(verbatim: host).font(.caption2).foregroundStyle(.secondary) }
        }
        .accessibilityIdentifier("AI.imageEmbed")
        .task(id: visible && shouldLoad ? attempts : nil) {
            guard visible, shouldLoad, thumbnail == nil, !failed else { return }
            do {
                let image = try await AIChatImageLoader.thumbnail(embed.source)
                try Task.checkCancellation()
                thumbnail = UIImage(cgImage: image)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}
