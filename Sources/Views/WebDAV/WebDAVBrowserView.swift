import SwiftUI

private enum WebDAVBrowserSort: String, CaseIterable, Identifiable {
    case nameAsc = "名称自然序"
    case modifiedDesc = "修改时间"
    case sizeDesc = "体积从大到小"

    var id: String { rawValue }
}

private enum WebDAVBrowserLayout: String, CaseIterable {
    case list
    case grid
}

private struct WebDAVDirectReaderPayload: Identifiable {
    let id = UUID()
    let manga: Manga
    let chapters: [MangaChapter]
    let initialChapter: MangaChapter
    let initialPageIndex: Int
}

/// WebDAV 远程目录与流式漫画浏览器
/// 专门适配 chfsgui / AList / NAS：
/// - 支持面包屑目录浏览、名称/时间/大小排序、关键词搜索与列表/网格视图切换
/// - 散图目录一键进入详情阅读/加入书架（或点单图从该页直读）
/// - 远端 .cbz / .zip / .epub 压缩包支持 HTTP Range 206 流式封面预览与秒开阅读
public struct WebDAVBrowserView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appVisualTheme) private var visualTheme
    @ObservedObject private var serverStore = WebDAVServerStore.shared

    public let server: WebDAVServerConfig

    @State private var currentPath: String
    @State private var items: [WebDAVFileItem] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    @State private var searchText = ""
    @State private var sortMode: WebDAVBrowserSort = .nameAsc
    @State private var layoutMode: WebDAVBrowserLayout = .list

    // 异步懒加载压缩包/子目录首图封面预览
    @State private var previewCoverMap: [String: String] = [:]
    @State private var coverPreloadTask: Task<Void, Never>?
    @State private var loadTask: Task<Void, Never>?

    // 推入 MangaDetailView（iOS 15 ~ iOS 26 通用绑定方式）
    @State private var pendingDetailManga: Manga?
    @State private var isShowingDetail = false

    // 直接打开阅读器（点击散图中的某一张从该页起读）
    @State private var directReaderPayload: WebDAVDirectReaderPayload?

    // 编辑服务器配置弹窗
    @State private var showingEditSheet = false

    public init(server: WebDAVServerConfig, initialPath: String = "/") {
        self.server = server
        _currentPath = State(initialValue: WebDAVEndpoint.normalizeRelativePath(initialPath))
    }

    private var liveServer: WebDAVServerConfig {
        serverStore.server(for: server.id) ?? server
    }

    private var themePalette: AppThemePalette {
        AppTheme.palette(for: visualTheme)
    }

    private var pathBreadcrumbs: [(title: String, path: String)] {
        var crumbs: [(String, String)] = [(liveServer.name, "/")]
        let clean = WebDAVEndpoint.normalizeRelativePath(currentPath)
        guard clean != "/" else { return crumbs }
        var accumulated = ""
        for comp in clean.split(separator: "/") {
            accumulated += "/\(comp)"
            crumbs.append((String(comp), accumulated))
        }
        return crumbs
    }

    private var currentFolderTitle: String {
        let clean = WebDAVEndpoint.normalizeRelativePath(currentPath)
        if clean == "/" { return liveServer.name }
        return (clean as NSString).lastPathComponent
    }

    private var directImages: [WebDAVFileItem] {
        items.filter(\.isImageFile)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var directArchives: [WebDAVFileItem] {
        items.filter(\.isStreamableZipArchive)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var directDirectories: [WebDAVFileItem] {
        items.filter(\.isDirectory)
    }

    private var filteredAndSortedItems: [WebDAVFileItem] {
        let kw = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = kw.isEmpty
            ? items
            : items.filter { $0.name.localizedCaseInsensitiveContains(kw) }

        return base.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory
            }
            switch sortMode {
            case .nameAsc:
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .modifiedDesc:
                let ld = lhs.modifiedAt ?? lhs.creationDate ?? .distantPast
                let rd = rhs.modifiedAt ?? rhs.creationDate ?? .distantPast
                if ld != rd { return ld > rd }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .sizeDesc:
                if lhs.size != rhs.size { return lhs.size > rhs.size }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }

    public var body: some View {
        ZStack {
            ArchivePageBackground()
                .ignoresSafeArea()

            VStack(spacing: 0) {
                breadcrumbBar
                searchAndActionHeader
                mainContent
            }

            // 兼容 iOS 15 ~ iOS 26 的隐藏式 NavigationLink
            NavigationLink(
                destination: Group {
                    if let target = pendingDetailManga {
                        MangaDetailView(manga: target)
                    } else {
                        EmptyView()
                    }
                },
                isActive: $isShowingDetail
            ) {
                EmptyView()
            }
            .hidden()
        }
        .navigationTitle(currentFolderTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 10) {
                    Menu {
                        Section("排序方式") {
                            ForEach(WebDAVBrowserSort.allCases) { mode in
                                Button {
                                    sortMode = mode
                                } label: {
                                    HStack {
                                        Text(mode.rawValue)
                                        if sortMode == mode {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }

                        Section("浏览视图") {
                            Button {
                                layoutMode = .list
                            } label: {
                                HStack {
                                    Text("详细列表")
                                    if layoutMode == .list { Image(systemName: "checkmark") }
                                }
                            }
                            Button {
                                layoutMode = .grid
                            } label: {
                                HStack {
                                    Text("封面网格")
                                    if layoutMode == .grid { Image(systemName: "checkmark") }
                                }
                            }
                        }

                        if !directDirectories.isEmpty || !directArchives.isEmpty || !directImages.isEmpty {
                            Section("当前目录动作") {
                                Button {
                                    openCurrentFolderAsManga()
                                } label: {
                                    Label("将当前目录作为漫画打开", systemImage: "book.closed")
                                }

                                if directArchives.count >= 2 {
                                    Button {
                                        openCurrentFolderAsCollection()
                                    } label: {
                                        Label("将目录下压缩包合并为多册合集", systemImage: "books.vertical")
                                    }
                                }
                            }
                        }

                        Section {
                            Button {
                                showingEditSheet = true
                            } label: {
                                Label("编辑服务器配置", systemImage: "slider.horizontal.3")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.system(size: 16, weight: .semibold))
                    }
                }
            }
        }
        .sheet(isPresented: $showingEditSheet) {
            WebDAVConfigSheet(editingConfig: liveServer) { _ in
                navigate(to: currentPath, forceReload: true)
            }
            .environmentObject(store)
        }
        .fullScreenCover(item: $directReaderPayload) { payload in
            ReaderView(
                manga: payload.manga,
                chapters: payload.chapters,
                initialChapter: payload.initialChapter,
                initialPageIndex: payload.initialPageIndex,
                initialPageOffsetRatio: nil
            )
            .environmentObject(store)
        }
        .task {
            if items.isEmpty && errorMessage == nil {
                navigate(to: currentPath, forceReload: true)
            }
        }
        .onDisappear {
            loadTask?.cancel()
            coverPreloadTask?.cancel()
        }
    }

    // MARK: - Subviews

    private var breadcrumbBar: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Array(pathBreadcrumbs.enumerated()), id: \.offset) { idx, crumb in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(themePalette.muted)
                        }

                        let isLast = idx == pathBreadcrumbs.count - 1
                        Button {
                            if !isLast {
                                navigate(to: crumb.path)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if idx == 0 {
                                    Image(systemName: "server.rack")
                                        .font(.caption2)
                                }
                                Text(crumb.title)
                                    .font(.caption.weight(isLast ? .bold : .medium))
                            }
                            .foregroundStyle(isLast ? themePalette.onAccent : themePalette.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .themeChipBackground(isSelected: isLast)
                        }
                        .buttonStyle(.plain)
                        .id(idx)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .onChange(of: currentPath) { _ in
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(max(0, pathBreadcrumbs.count - 1), anchor: .trailing)
                }
            }
        }
        .background(themePalette.surface.opacity(0.6))
    }

    private var searchAndActionHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(themePalette.muted)

                TextField("过滤当前目录文件夹 / 压缩包 / 图片...", text: $searchText)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(themePalette.muted)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        layoutMode = (layoutMode == .list) ? .grid : .list
                    }
                } label: {
                    Image(systemName: layoutMode == .list ? "square.grid.2x2" : "list.bullet")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(themePalette.accent)
                        .padding(5)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("切换视图样式")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .themeSearchBarContainer()
            .padding(.horizontal, 16)
            .padding(.top, 6)

            // 针对散图目录 / 多册归档目录的智能直读卡片
            if !directImages.isEmpty {
                quickActionBanner(
                    icon: "photo.stack.fill",
                    title: "当前目录包含 \(directImages.count) 张散装漫画图片",
                    subtitle: "点击右侧立即作为整部漫画阅读或加入书架",
                    buttonTitle: "直读目录",
                    accentColor: themePalette.accent
                ) {
                    openCurrentFolderAsManga()
                }
            } else if directArchives.count >= 2 {
                quickActionBanner(
                    icon: "books.vertical.fill",
                    title: "本目录含 \(directArchives.count) 册压缩包（\(WebDAVMangaSource.formatBytes(directArchives.reduce(0) { $0 + $1.size }))）",
                    subtitle: "支持一键打包为多册合集流式阅读与追更",
                    buttonTitle: "作为合集打开",
                    accentColor: themePalette.accent
                ) {
                    openCurrentFolderAsCollection()
                }
            }
        }
        .padding(.bottom, 6)
    }

    private func quickActionBanner(
        icon: String,
        title: String,
        subtitle: String,
        buttonTitle: String,
        accentColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(accentColor)
                .frame(width: 34, height: 34)
                .background(themePalette.accentSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(themePalette.ink)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(themePalette.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button(action: action) {
                Text(buttonTitle)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(themePalette.onAccent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        RoundedRectangle(cornerRadius: themePalette.isArchive ? 5 : 8, style: .continuous)
                            .fill(accentColor)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .themeCardPanel(defaultCornerRadius: 12)
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private var mainContent: some View {
        if isLoading && items.isEmpty {
            VStack(spacing: 12) {
                ProgressView("正在读取远端目录...")
                Text(currentPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(themePalette.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, items.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.system(size: 40))
                    .foregroundStyle(.orange)
                Text("读取 WebDAV 目录失败")
                    .font(.headline)
                    .foregroundStyle(themePalette.ink)
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(themePalette.muted)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                HStack(spacing: 12) {
                    if currentPath != "/" {
                        Button("返回上一级") {
                            let parent = (currentPath as NSString).deletingLastPathComponent
                            navigate(to: parent.isEmpty ? "/" : parent)
                        }
                        .buttonStyle(.bordered)
                    }
                    Button("重试") {
                        navigate(to: currentPath, forceReload: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if filteredAndSortedItems.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "folder")
                    .font(.system(size: 38))
                    .foregroundStyle(themePalette.muted)
                Text(searchText.isEmpty ? "当前目录为空" : "没有匹配「\(searchText)」的文件")
                    .font(.subheadline)
                    .foregroundStyle(themePalette.muted)
                if currentPath != "/" {
                    Button("返回上一级") {
                        let parent = (currentPath as NSString).deletingLastPathComponent
                        navigate(to: parent.isEmpty ? "/" : parent)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                if currentPath != "/" {
                    Button {
                        let parent = (currentPath as NSString).deletingLastPathComponent
                        navigate(to: parent.isEmpty ? "/" : parent)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(themePalette.accent)
                            Text("返回上级目录")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(themePalette.ink)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .themeCardPanel(defaultCornerRadius: 10)
                        .padding(.horizontal, 16)
                        .padding(.top, 6)
                    }
                    .buttonStyle(.plain)
                }

                if layoutMode == .grid {
                    gridContent
                } else {
                    listContent
                }
            }
            .refreshable {
                await loadDirectoryAsync(path: currentPath)
            }
            .compatTopScrollEdgeSoftEffect()
        }
    }

    private var listContent: some View {
        LazyVStack(spacing: 8) {
            ForEach(filteredAndSortedItems) { item in
                itemListRow(item)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var gridContent: some View {
        let cols = [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
        ]
        return LazyVGrid(columns: cols, spacing: 14) {
            ForEach(filteredAndSortedItems) { item in
                itemGridCard(item)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Row & Grid Card

    @ViewBuilder
    private func itemListRow(_ item: WebDAVFileItem) -> some View {
        let previewURL = resolvedPreviewURL(for: item)

        HStack(spacing: 12) {
            Button {
                handleTap(item: item)
            } label: {
                HStack(spacing: 12) {
                    thumbnailView(item: item, previewURL: previewURL, width: 46, height: 62)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(themePalette.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        HStack(spacing: 6) {
                            badgeTag(for: item)

                            if !item.isDirectory && item.size > 0 {
                                Text(WebDAVMangaSource.formatBytes(item.size))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(themePalette.muted)
                            }

                            if let mod = item.modifiedAt {
                                Text(Self.shortDateFormatter.string(from: mod))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(themePalette.muted)
                            }
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if item.isDirectory {
                Button {
                    openSubFolderAsManga(item)
                } label: {
                    Text("直读")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(themePalette.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(themePalette.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("将「\(item.name)」直接作为漫画打开")

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(themePalette.muted)
            } else if item.isStreamableZipArchive {
                Image(systemName: liveServer.supportRangeRequest ? "bolt.fill" : "doc.zipper")
                    .font(.caption)
                    .foregroundStyle(liveServer.supportRangeRequest ? Color.green : themePalette.muted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .themeCardPanel(defaultCornerRadius: 11)
        .contextMenu {
            itemContextMenu(for: item)
        }
    }

    @ViewBuilder
    private func itemGridCard(_ item: WebDAVFileItem) -> some View {
        let previewURL = resolvedPreviewURL(for: item)

        Button {
            handleTap(item: item)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    thumbnailView(item: item, previewURL: previewURL, width: nil, height: 150)

                    if item.isStreamableZipArchive {
                        Text(item.fileExtension.uppercased())
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .padding(5)
                    }
                }

                Text(item.name)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(themePalette.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if !item.isDirectory && item.size > 0 {
                    Text(WebDAVMangaSource.formatBytes(item.size))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(themePalette.muted)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            itemContextMenu(for: item)
        }
    }

    @ViewBuilder
    private func thumbnailView(item: WebDAVFileItem, previewURL: String?, width: CGFloat?, height: CGFloat) -> some View {
        let radius: CGFloat = themePalette.isArchive ? 6 : 8
        Group {
            if let previewURL, !previewURL.isEmpty {
                AsyncMangaCoverView(urlString: previewURL, headers: [:], cornerRadius: radius)
            } else {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(themePalette.surfaceSubtle)
                    .overlay {
                        if item.isDirectory {
                            Image(systemName: "folder.fill")
                                .font(.title2)
                                .foregroundStyle(Color.orange.opacity(0.85))
                        } else if item.isStreamableZipArchive {
                            Image(systemName: "doc.zipper")
                                .font(.title2)
                                .foregroundStyle(themePalette.accent)
                        } else if item.isImageFile {
                            Image(systemName: "photo")
                                .font(.title2)
                                .foregroundStyle(themePalette.accent)
                        } else {
                            Image(systemName: "doc")
                                .font(.title2)
                                .foregroundStyle(themePalette.muted)
                        }
                    }
                    .overlay {
                        if themePalette.isArchive {
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(themePalette.hairline, lineWidth: 0.65)
                        }
                    }
            }
        }
        .frame(width: width, height: height)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .clipped()
    }

    @ViewBuilder
    private func badgeTag(for item: WebDAVFileItem) -> some View {
        if item.isDirectory {
            tagPill("文件夹", color: .orange)
        } else if item.isStreamableZipArchive {
            tagPill(liveServer.supportRangeRequest ? "\(item.fileExtension.uppercased()) · 流式" : item.fileExtension.uppercased(), color: .green)
        } else if item.isImageFile {
            tagPill("图片", color: .blue)
        } else {
            tagPill(item.fileExtension.isEmpty ? "文件" : item.fileExtension.uppercased(), color: .gray)
        }
    }

    private func tagPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .foregroundStyle(color)
    }

    @ViewBuilder
    private func itemContextMenu(for item: WebDAVFileItem) -> some View {
        if item.isDirectory {
            Button {
                navigate(to: item.relativePath)
            } label: {
                Label("进入浏览目录", systemImage: "folder")
            }

            Button {
                openSubFolderAsManga(item)
            } label: {
                Label("作为漫画打开（阅读 / 收藏）", systemImage: "book.closed")
            }

            Button {
                let targetManga = WebDAVMangaSource.makeMangaForVolumeCollection(
                    serverID: liveServer.id,
                    folderPath: item.relativePath,
                    folderName: item.name,
                    archiveCount: 0
                )
                pushDetail(targetManga)
            } label: {
                Label("作为多册合集打开", systemImage: "books.vertical")
            }
        } else if item.isStreamableZipArchive {
            Button {
                handleTap(item: item)
            } label: {
                Label("流式阅读该压缩包", systemImage: "bolt.fill")
            }
        } else if item.isImageFile {
            Button {
                handleTap(item: item)
            } label: {
                Label("从该图片开始阅读本目录", systemImage: "play.fill")
            }
        }
    }

    // MARK: - Actions & Networking

    private func resolvedPreviewURL(for item: WebDAVFileItem) -> String? {
        if let cached = previewCoverMap[item.relativePath] {
            return cached
        }
        if item.isImageFile {
            return WebDAVURLCodec.imageURLString(serverID: liveServer.id, remotePath: item.relativePath)
        }
        return nil
    }

    private func navigate(to path: String, forceReload: Bool = false) {
        let normalized = WebDAVEndpoint.normalizeRelativePath(path)
        if !forceReload && normalized == currentPath && !items.isEmpty {
            return
        }
        currentPath = normalized
        searchText = ""
        loadTask?.cancel()
        coverPreloadTask?.cancel()
        loadTask = Task {
            await loadDirectoryAsync(path: normalized)
        }
    }

    @MainActor
    private func loadDirectoryAsync(path: String) async {
        isLoading = true
        errorMessage = nil
        do {
            let fetched = try await WebDAVClient.shared.listDirectory(
                serverID: liveServer.id,
                relativePath: path
            )
            guard !Task.isCancelled else { return }
            items = fetched
            isLoading = false
            schedulePreviewPreload(for: fetched)
        } catch is CancellationError {
            isLoading = false
        } catch {
            guard !Task.isCancelled else { return }
            items = []
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func schedulePreviewPreload(for fetchedItems: [WebDAVFileItem]) {
        coverPreloadTask?.cancel()
        let archives = fetchedItems.filter(\.isStreamableZipArchive).prefix(12)
        guard liveServer.supportRangeRequest, !archives.isEmpty else { return }

        let serverID = liveServer.id
        coverPreloadTask = Task {
            await withTaskGroup(of: (String, String?).self) { group in
                var iterator = archives.makeIterator()
                for _ in 0..<3 {
                    if let arc = iterator.next() {
                        group.addTask {
                            await Self.extractArchiveCoverURL(serverID: serverID, item: arc)
                        }
                    }
                }
                while let (path, url) = await group.next() {
                    if Task.isCancelled { break }
                    if let url {
                        await MainActor.run {
                            previewCoverMap[path] = url
                        }
                    }
                    if let next = iterator.next() {
                        group.addTask {
                            await Self.extractArchiveCoverURL(serverID: serverID, item: next)
                        }
                    }
                }
            }
        }
    }

    private static func extractArchiveCoverURL(serverID: String, item: WebDAVFileItem) async -> (String, String?) {
        guard let index = try? await WebDAVZipStreamer.shared.loadIndex(
            serverID: serverID,
            remotePath: item.relativePath,
            knownSize: item.size,
            knownETag: item.eTag
        ),
        let first = index.entries.first else {
            return (item.relativePath, nil)
        }
        let url = WebDAVURLCodec.zipEntryURLString(
            serverID: serverID,
            archivePath: item.relativePath,
            entry: first,
            archiveFileSize: index.fileSize
        )
        return (item.relativePath, url)
    }

    private func handleTap(item: WebDAVFileItem) {
        if item.isDirectory {
            navigate(to: item.relativePath)
            return
        }

        if item.isStreamableZipArchive {
            let preview = previewCoverMap[item.relativePath]
            let desc = WebDAVMangaDescriptor(
                serverID: liveServer.id,
                remotePath: item.relativePath,
                kind: .archiveFile,
                size: item.size,
                eTag: item.eTag
            )
            let cleanTitle = (item.name as NSString).deletingPathExtension
            let sizeText = WebDAVMangaSource.formatBytes(item.size)
            let manga = Manga(
                id: desc.encodedID(),
                sourceID: liveServer.mangaSourceID,
                title: cleanTitle.isEmpty ? item.name : cleanTitle,
                author: "WebDAV · \(liveServer.name)",
                coverURL: preview ?? "",
                summary: "WebDAV 压缩包：\(item.relativePath)（\(sizeText)，HTTP Range 流式阅读）",
                tags: ["WebDAV", item.fileExtension.uppercased(), sizeText],
                statusText: ""
            )
            pushDetail(manga)
            return
        }

        if item.isImageFile {
            let sortedImgs = directImages
            guard let pageIdx = sortedImgs.firstIndex(where: { $0.relativePath == item.relativePath }) else {
                openCurrentFolderAsManga()
                return
            }
            let manga = WebDAVMangaSource.makeMangaForFolder(
                serverID: liveServer.id,
                folderPath: currentPath,
                folderName: currentFolderTitle,
                directImages: sortedImgs,
                subDirectoriesCount: directDirectories.count
            )
            let chDesc = WebDAVChapterDescriptor(
                kind: .remoteFolderImages,
                serverID: liveServer.id,
                remotePath: currentPath
            )
            let chapter = MangaChapter(
                id: chDesc.encodedID(),
                mangaID: manga.id,
                title: "全一册（\(sortedImgs.count) 页）",
                number: 1,
                updatedAt: "\(sortedImgs.count) 页"
            )
            store.recordHistoryView(manga: manga)
            directReaderPayload = WebDAVDirectReaderPayload(
                manga: manga,
                chapters: [chapter],
                initialChapter: chapter,
                initialPageIndex: pageIdx
            )
        }
    }

    private func openCurrentFolderAsManga() {
        let manga = WebDAVMangaSource.makeMangaForFolder(
            serverID: liveServer.id,
            folderPath: currentPath,
            folderName: currentFolderTitle,
            directImages: directImages,
            subDirectoriesCount: directDirectories.count
        )
        pushDetail(manga)
    }

    private func openCurrentFolderAsCollection() {
        var manga = WebDAVMangaSource.makeMangaForVolumeCollection(
            serverID: liveServer.id,
            folderPath: currentPath,
            folderName: currentFolderTitle,
            archiveCount: directArchives.count
        )
        if let firstArc = directArchives.first, let cover = previewCoverMap[firstArc.relativePath] {
            manga.coverURL = cover
        }
        pushDetail(manga)
    }

    private func openSubFolderAsManga(_ item: WebDAVFileItem) {
        let manga = WebDAVMangaSource.makeMangaForFolder(
            serverID: liveServer.id,
            folderPath: item.relativePath,
            folderName: item.name,
            directImages: [],
            subDirectoriesCount: 0
        )
        pushDetail(manga)
    }

    private func pushDetail(_ manga: Manga) {
        pendingDetailManga = manga
        isShowingDetail = true
    }

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()
}
