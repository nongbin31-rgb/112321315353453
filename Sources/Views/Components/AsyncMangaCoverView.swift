import SwiftUI

/// 异步在线封面加载视图
public struct AsyncMangaCoverView: View {
    @Environment(\.appVisualTheme) private var visualTheme

    let urlString: String
    var headers: [String: String] = [:]
    var cornerRadius: CGFloat = 10

    @State private var image: UIImage?
    @State private var isLoading = false

    public var body: some View {
        let palette = AppTheme.palette(for: visualTheme)
        let effectiveRadius = cornerRadius > 0
            ? palette.resolvedCoverRadius(defaultRadius: cornerRadius)
            : 0

        RoundedRectangle(cornerRadius: effectiveRadius, style: .continuous)
            .fill(palette.surfaceSubtle)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else if isLoading {
                    ProgressView()
                } else {
                    Image(systemName: "book.closed")
                        .font(.title2)
                        .foregroundStyle(palette.muted)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: effectiveRadius, style: .continuous))
            .overlay(
                Group {
                    if palette.isArchive && effectiveRadius > 0 {
                        RoundedRectangle(cornerRadius: effectiveRadius, style: .continuous)
                            .strokeBorder(palette.hairline, lineWidth: 0.65)
                    }
                }
            )
            .contentShape(RoundedRectangle(cornerRadius: effectiveRadius, style: .continuous))
            .task(id: urlString) {
                guard !urlString.isEmpty else { return }
                isLoading = true
                defer { isLoading = false }
                image = try? await OnlineImageLoader.shared.loadImage(urlString: urlString, headers: headers)
            }
    }
}
