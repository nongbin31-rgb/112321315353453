import SwiftUI

public enum AppTab: Hashable {
    case bookshelf
    case discover
    case history
}

public struct RootTabView: View {
    @EnvironmentObject private var store: AppStore
    @State private var selectedTab: AppTab = .discover
    @State private var externalImportBanner: String?
    @State private var bannerDismissTask: Task<Void, Never>?

    public init() {}

    public var body: some View {
        let palette = AppTheme.palette(for: store.appVisualTheme)
        TabView(selection: $selectedTab) {
            BookshelfView(selectedTab: $selectedTab)
                .environment(\.appVisualTheme, store.appVisualTheme)
                .environment(\.appGlassBlur, store.appGlassBlur)
                .environment(\.appGlassOpacity, store.appGlassOpacity)
                .tabItem {
                    Label("书架", systemImage: "books.vertical")
                }
                .tag(AppTab.bookshelf)

            DiscoverView()
                .environment(\.appVisualTheme, store.appVisualTheme)
                .environment(\.appGlassBlur, store.appGlassBlur)
                .environment(\.appGlassOpacity, store.appGlassOpacity)
                .tabItem {
                    Label("发现", systemImage: "safari")
                }
                .tag(AppTab.discover)

            ReadingHistoryView(selectedTab: $selectedTab)
                .environment(\.appVisualTheme, store.appVisualTheme)
                .environment(\.appGlassBlur, store.appGlassBlur)
                .environment(\.appGlassOpacity, store.appGlassOpacity)
                .tabItem {
                    Label("足迹", systemImage: "clock.arrow.circlepath")
                }
                .tag(AppTab.history)
        }
        .environment(\.appVisualTheme, store.appVisualTheme)
        .environment(\.appGlassBlur, store.appGlassBlur)
        .environment(\.appGlassOpacity, store.appGlassOpacity)
        .tint(palette.isArchive ? palette.ink : .accentColor)
        .overlay(alignment: .top) {
            if let message = externalImportBanner {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                    Text(message)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(palette.isArchive ? palette.onAccent : .white)
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(
                        cornerRadius: palette.isArchive ? 4.5 : 999,
                        style: .continuous
                    )
                    .fill(palette.isArchive ? palette.accent : Color.black.opacity(0.84))
                )
                .shadow(color: Color.black.opacity(palette.isArchive ? 0.12 : 0.24), radius: 10, y: 4)
                .padding(.top, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.30, dampingFraction: 0.85), value: externalImportBanner)
        .onOpenURL { url in
            guard url.isFileURL, LocalMangaFormat.detect(from: url) != nil else { return }
            Task {
                let outcome = await store.importLocalMangaFiles(urls: [url])
                if let first = outcome.imported.first {
                    selectedTab = .bookshelf
                    showExternalBanner("已导入本地漫画「\(first.title)」")
                } else {
                    showExternalBanner("外部文件导入失败，请确认格式有效")
                }
            }
        }
    }

    private func showExternalBanner(_ text: String) {
        bannerDismissTask?.cancel()
        externalImportBanner = text
        bannerDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            guard !Task.isCancelled else { return }
            externalImportBanner = nil
        }
    }
}
