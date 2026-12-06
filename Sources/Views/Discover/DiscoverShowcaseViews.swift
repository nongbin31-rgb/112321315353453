import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 多频道橱窗数据模型与并发聚合控制器

struct ShowcaseChannelSection: Identifiable, Equatable {
    let category: MangaCategoryOption
    let displayTitle: String
    var items: [Manga]

    var id: String { category.id }
}

/// 按图源缓存并并发拉取多频道数据的控制器（支持从详情页 / 二级分类页零延迟秒回）
@MainActor
final class DiscoverShowcaseController: ObservableObject {
    @Published private(set) var heroItems: [Manga] = []
    @Published private(set) var channels: [ShowcaseChannelSection] = []
    @Published private(set) var extraCategories: [MangaCategoryOption] = []
    @Published private(set) var isInitialLoading: Bool = false
    @Published private(set) var errorMessage: String?

    private struct SourceSnapshot {
        let heroItems: [Manga]
        let channels: [ShowcaseChannelSection]
        let extraCategories: [MangaCategoryOption]
        let fetchedAt: Date
    }

    private var cache: [String: SourceSnapshot] = [:]
    private var activeSourceID: String = ""
    private var loadGeneration: Int = 0
    private var currentTask: Task<Void, Never>?

    var allLoadedMangas: [Manga] {
        var result: [Manga] = []
        var seen = Set<String>()
        for item in heroItems where seen.insert(item.compositeKey).inserted {
            result.append(item)
        }
        for channel in channels {
            for item in channel.items where seen.insert(item.compositeKey).inserted {
                result.append(item)
            }
        }
        return result
    }

    func ensureLoaded(source: MangaSourceConfig?, store: AppStore, forceRefresh: Bool = false) async {
        guard let source, let adapter = store.adapter(for: source.id) else {
            activeSourceID = ""
            heroItems = []
            channels = []
            extraCategories = []
            isInitialLoading = false
            errorMessage = "当前没有启用的在线图源，请在左上角菜单「管理源站」中启用。"
            return
        }

        if !forceRefresh,
           let snapshot = cache[source.id],
           !snapshot.channels.isEmpty {
            activeSourceID = source.id
            heroItems = snapshot.heroItems
            channels = snapshot.channels
            extraCategories = snapshot.extraCategories
            errorMessage = nil
            isInitialLoading = false
            return
        }

        currentTask?.cancel()
        loadGeneration += 1
        let generation = loadGeneration
        activeSourceID = source.id

        if forceRefresh || channels.isEmpty || cache[source.id] == nil {
            if cache[source.id] == nil {
                heroItems = []
                channels = []
                extraCategories = []
            }
        }

        isInitialLoading = channels.isEmpty
        errorMessage = nil

        let plan = Self.buildChannelPlan(for: source, categories: adapter.exploreCategories)
        extraCategories = plan.overflow

        if forceRefresh {
            await adapter.resetPaginationCache(scope: .explore)
        }

        var loadedMap: [String: [Manga]] = [:]
        var firstError: Error?

        // 首波并发拉取前 3 个核心频道，最快点亮巨幕与首屏泳道
        let primarySlice = Array(plan.featured.prefix(3))
        let secondarySlice = Array(plan.featured.dropFirst(3))

        await withTaskGroup(of: (String, Result<[Manga], Error>).self) { group in
            for cat in primarySlice {
                group.addTask {
                    do {
                        let res: MangaPagedResult
                        if cat.id.isEmpty {
                            res = try await adapter.fetchPopularPaged(page: 1)
                        } else {
                            res = try await adapter.fetchPopularPaged(category: cat.id, page: 1)
                        }
                        return (cat.id, .success(res.items))
                    } catch {
                        return (cat.id, .failure(error))
                    }
                }
            }

            for await (catID, outcome) in group {
                switch outcome {
                case .success(let items) where !items.isEmpty:
                    loadedMap[catID] = items
                case .success:
                    break
                case .failure(let err):
                    if firstError == nil { firstError = err }
                }
            }
        }

        guard !Task.isCancelled, generation == loadGeneration else { return }

        if !loadedMap.isEmpty {
            applyLoadedChannels(
                sourceID: source.id,
                featured: plan.featured,
                overflow: plan.overflow,
                loadedMap: loadedMap
            )
            isInitialLoading = false
        }

        // 第二波补充其余泳道，丰富向下浏览深度且不阻塞首屏交互
        if !secondarySlice.isEmpty {
            await withTaskGroup(of: (String, Result<[Manga], Error>).self) { group in
                for cat in secondarySlice {
                    group.addTask {
                        do {
                            let res = try await adapter.fetchPopularPaged(category: cat.id, page: 1)
                            return (cat.id, .success(res.items))
                        } catch {
                            return (cat.id, .failure(error))
                        }
                    }
                }

                for await (catID, outcome) in group {
                    if case .success(let items) = outcome, !items.isEmpty {
                        loadedMap[catID] = items
                    }
                }
            }
        }

        guard !Task.isCancelled, generation == loadGeneration else { return }
        isInitialLoading = false

        if loadedMap.isEmpty {
            if channels.isEmpty {
                errorMessage = firstError?.localizedDescription ?? "暂时无法获取该图源内容，请下拉重试或切换节点。"
            }
        } else {
            applyLoadedChannels(
                sourceID: source.id,
                featured: plan.featured,
                overflow: plan.overflow,
                loadedMap: loadedMap
            )
        }
    }

    private func applyLoadedChannels(
        sourceID: String,
        featured: [MangaCategoryOption],
        overflow: [MangaCategoryOption],
        loadedMap: [String: [Manga]]
    ) {
        var builtChannels: [ShowcaseChannelSection] = []
        for cat in featured {
            if let items = loadedMap[cat.id], !items.isEmpty {
                let cleanTitle = Self.displayShelfTitle(for: cat)
                builtChannels.append(
                    ShowcaseChannelSection(
                        category: cat,
                        displayTitle: cleanTitle,
                        items: items
                    )
                )
            }
        }

        guard !builtChannels.isEmpty else { return }

        // 巨幕轮播精选：优先从「热门 / 排行」泳道取前 7 部有封面的作品，并使下方第 1 泳道错位展示避免视觉完全重复
        let heroPool = builtChannels.first?.items ?? []
        var pickedHero: [Manga] = []
        var seenKeys = Set<String>()
        for manga in heroPool where !manga.coverURL.isEmpty {
            if seenKeys.insert(manga.compositeKey).inserted {
                pickedHero.append(manga)
                if pickedHero.count >= 7 { break }
            }
        }
        if pickedHero.count < 5 {
            for channel in builtChannels.dropFirst() {
                for manga in channel.items where !manga.coverURL.isEmpty {
                    if seenKeys.insert(manga.compositeKey).inserted {
                        pickedHero.append(manga)
                        if pickedHero.count >= 7 { break }
                    }
                }
                if pickedHero.count >= 7 { break }
            }
        }

        self.heroItems = pickedHero
        self.channels = builtChannels
        self.extraCategories = overflow
        self.errorMessage = nil
        self.cache[sourceID] = SourceSnapshot(
            heroItems: pickedHero,
            channels: builtChannels,
            extraCategories: overflow,
            fetchedAt: Date()
        )
    }

    /// 根据图源分类智能编排橱窗泳道顺序（将人气/周榜提至首屏「热门」位，兼顾最新与特色分区）
    private static func buildChannelPlan(
        for source: MangaSourceConfig,
        categories: [MangaCategoryOption]
    ) -> (featured: [MangaCategoryOption], overflow: [MangaCategoryOption]) {
        guard !categories.isEmpty else {
            return ([MangaCategoryOption(id: "", title: "热门精选")], [])
        }

        var ordered: [MangaCategoryOption] = []
        var usedIDs = Set<String>()

        func appendMatching(_ predicate: (MangaCategoryOption) -> Bool) {
            if let match = categories.first(where: { !usedIDs.contains($0.id) && predicate($0) }) {
                usedIDs.insert(match.id)
                ordered.append(match)
            }
        }

        if source.kind == .jm {
            // 禁漫天堂优先将「最新」排在首位以驱动顶部巨幕实时刷新，紧接「周排行」
            appendMatching { cat in
                cat.id == "0:mr" || cat.title.contains("最新")
            }
            appendMatching { cat in
                cat.title.contains("周排行") || cat.title.contains("人气") || cat.title.contains("热门")
            }
        } else {
            // 1. 优先把人气榜 / 热门放在第 1 泳道
            appendMatching { cat in
                cat.title.contains("人气") || cat.title.contains("周排行") || cat.title.contains("热门")
            }
            // 2. 紧跟最新 / 全部更新流
            appendMatching { cat in
                cat.title.contains("最新") || cat.title == "全部"
            }
        }
        // 3. 热门品类泳道（韩漫 / 日漫 / 单行本 / 同人 / 月榜 / 完结）
        let preferredKeywords = ["韩漫", "日漫", "单行本", "单本", "同人", "月排行", "完结", "热血", "恋爱"]
        for kw in preferredKeywords {
            if ordered.count >= 5 { break }
            appendMatching { $0.title.contains(kw) }
        }
        // 4. 补齐至最多 5 条横向泳道
        for cat in categories where !usedIDs.contains(cat.id) {
            if ordered.count >= 5 { break }
            usedIDs.insert(cat.id)
            ordered.append(cat)
        }

        let remaining = categories.filter { !usedIDs.contains($0.id) }
        return (ordered, remaining)
    }

    private static func displayShelfTitle(for category: MangaCategoryOption) -> String {
        if category.title == "全部" {
            return "最新更新"
        }
        if category.title == "人气榜" {
            return "热门"
        }
        return category.title
    }
}

// MARK: - 沉浸橱窗主视图（全屏巨幕轮播 + 悬浮液态胶囊栏 + 多频道横向泳道）

struct DiscoverImmersiveShowcaseView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme

    @ObservedObject var showcaseController: DiscoverShowcaseController
    let activeSource: MangaSourceConfig?

    @StateObject private var scrollBarController = CollapsibleHeaderController()
    @State private var heroSelection: Int = 0
    @State private var lastManualHeroSwipeAt: Date = .distantPast
    @State private var showingSourceManagerSheet = false
    @State private var showingSettingsSheet = false
    @State private var containerWidth: CGFloat = UIScreen.main.bounds.width
    @State private var resolvedTopSafeInset: CGFloat = AppDesignStyle.usesLiquidGlass ? 104 : 54

    private let autoAdvanceTimer = Timer.publish(every: 5.5, on: .main, in: .common).autoconnect()

    private var themePalette: AppThemePalette {
        AppTheme.palette(for: visualTheme)
    }

    private var suggestedSearchTags: [String] {
        var counts: [String: Int] = [:]
        for manga in showcaseController.allLoadedMangas {
            for rawTag in manga.tags {
                let tag = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tag.isEmpty,
                      tag.count <= 12,
                      !MangaSerialStatusHelper.isStatusTag(tag),
                      tag != "绅士漫画",
                      tag != "禁漫单行本" else {
                    continue
                }
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key < rhs.key
            }
            .prefix(8)
            .map(\.key)
    }

    var body: some View {
        Group {
            if AppDesignStyle.usesLiquidGlass {
                nativeGlassShowcaseBody
            } else {
                legacyFloatingShowcaseBody
            }
        }
        .compatSplitLeadingAndTrailingToolbar(
            enabled: AppDesignStyle.usesLiquidGlass,
            leading: {
                sourcePickerMenu(isNativeToolbar: true)
            },
            trailingFirst: {
                NavigationLink(
                    destination: MangaSearchView(
                        initialQuery: "",
                        initialSourceID: activeSource?.id,
                        suggestedTags: suggestedSearchTags,
                        autoSubmit: false
                    )
                ) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .semibold))
                }
                .accessibilityLabel("搜索漫画")
            },
            trailingSecond: {
                moreOptionsMenu(isNativeToolbar: true)
            }
        )
        .task(id: activeSource?.id ?? "none") {
            heroSelection = 0
            scrollBarController.resetForContentReload()
            await showcaseController.ensureLoaded(
                source: activeSource,
                store: store,
                forceRefresh: false
            )
        }
        .onReceive(autoAdvanceTimer) { _ in
            let count = showcaseController.heroItems.count
            guard count > 1 else { return }
            guard Date().timeIntervalSince(lastManualHeroSwipeAt) >= 4.5 else { return }
            withAnimation(.easeInOut(duration: 0.45)) {
                heroSelection = (heroSelection + 1) % count
            }
        }
        .sheet(isPresented: $showingSourceManagerSheet) {
            SourceManagementView(embeddedInNavigation: false)
                .environmentObject(store)
        }
        .sheet(isPresented: $showingSettingsSheet) {
            SettingsView(embeddedInNavigation: false)
                .environmentObject(store)
        }
    }

    /// iOS 26 原生 Liquid Glass 导航栏模式：顶部按钮常驻原生液态玻璃工具栏，下滑时呈现与「更多」页同款原生透明变径高斯钟罩
    private var nativeGlassShowcaseBody: some View {
        Group {
            if showcaseController.isInitialLoading && showcaseController.channels.isEmpty {
                showcaseLoadingSkeleton(safeTop: resolvedTopSafeInset, screenWidth: containerWidth)
            } else if let errorMessage = showcaseController.errorMessage, showcaseController.channels.isEmpty {
                showcaseErrorState(message: errorMessage, safeTop: resolvedTopSafeInset)
            } else {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 0) {
                        if !showcaseController.heroItems.isEmpty {
                            ShowcaseHeroCarouselView(
                                items: showcaseController.heroItems,
                                selection: $heroSelection,
                                safeTopInset: resolvedTopSafeInset,
                                containerWidth: containerWidth,
                                usesNativeNavBar: true,
                                onUserInteract: {
                                    lastManualHeroSwipeAt = Date()
                                }
                            )
                        }

                        LazyVStack(spacing: 24) {
                            ForEach(showcaseController.channels) { section in
                                ShowcaseChannelShelfRow(
                                    section: section,
                                    source: activeSource,
                                    store: store
                                )
                            }

                            if !showcaseController.extraCategories.isEmpty, let source = activeSource {
                                extraCategoryExplorerSection(
                                    categories: showcaseController.extraCategories,
                                    source: source
                                )
                            }
                        }
                        .padding(.top, 14)
                        .padding(.bottom, 34)
                    }
                    .background(
                        ScrollViewAncestorProbe(controller: scrollBarController)
                    )
                }
                .compatTopScrollEdgeSoftEffect()
                .compatBottomScrollEdgeHidden(true)
                .refreshable {
                    await showcaseController.ensureLoaded(
                        source: activeSource,
                        store: store,
                        forceRefresh: true
                    )
                }
            }
        }
        .overlay(alignment: .bottom) {
            DockUnderlay(isVisible: !showcaseController.channels.isEmpty || !showcaseController.heroItems.isEmpty)
        }
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        if proxy.size.width > 10 {
                            containerWidth = proxy.size.width
                        }
                        if proxy.safeAreaInsets.top > 10 {
                            resolvedTopSafeInset = proxy.safeAreaInsets.top
                        }
                    }
                    .onChange(of: proxy.size.width) { newWidth in
                        if newWidth > 10 {
                            containerWidth = newWidth
                        }
                    }
                    .onChange(of: proxy.safeAreaInsets.top) { newTop in
                        if newTop > 10 {
                            resolvedTopSafeInset = newTop
                        }
                    }
            }
        )
        .onAppear {
            scrollBarController.hideTopEdgeEffectAtRest = true
            scrollBarController.disableSystemBottomEdgeEffect = true
            scrollBarController.disableRefreshControlOffset = true
            scrollBarController.forceExpanded = true
        }
    }

    /// iOS 15 兼容模式：顶部悬浮玻璃胶囊按钮常驻不隐藏，下滑时背后平滑淡入通透渐进高斯模糊钟罩
    private var legacyFloatingShowcaseBody: some View {
        GeometryReader { outerGeo in
            let safeTop = Self.effectiveTopSafeInset(from: outerGeo)

            ZStack(alignment: .top) {
                if showcaseController.isInitialLoading && showcaseController.channels.isEmpty {
                    showcaseLoadingSkeleton(safeTop: safeTop, screenWidth: outerGeo.size.width)
                } else if let errorMessage = showcaseController.errorMessage, showcaseController.channels.isEmpty {
                    showcaseErrorState(message: errorMessage, safeTop: safeTop)
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(spacing: 0) {
                            if !showcaseController.heroItems.isEmpty {
                                ShowcaseHeroCarouselView(
                                    items: showcaseController.heroItems,
                                    selection: $heroSelection,
                                    safeTopInset: safeTop,
                                    containerWidth: outerGeo.size.width,
                                    usesNativeNavBar: false,
                                    onUserInteract: {
                                        lastManualHeroSwipeAt = Date()
                                    }
                                )
                            } else {
                                Color.clear.frame(height: 56)
                            }

                            LazyVStack(spacing: 24) {
                                ForEach(showcaseController.channels) { section in
                                    ShowcaseChannelShelfRow(
                                        section: section,
                                        source: activeSource,
                                        store: store
                                    )
                                }

                                if !showcaseController.extraCategories.isEmpty, let source = activeSource {
                                    extraCategoryExplorerSection(
                                        categories: showcaseController.extraCategories,
                                        source: source
                                    )
                                }
                            }
                            .padding(.top, 14)
                            .padding(.bottom, 20)
                        }
                        .background(
                            ScrollViewAncestorProbe(controller: scrollBarController)
                        )
                    }
                    .coordinateSpace(name: "showcase_scroll")
                    .ignoresSafeArea(edges: .top)
                    .compatBottomScrollEdgeHidden(true)
                    .refreshable {
                        await showcaseController.ensureLoaded(
                            source: activeSource,
                            store: store,
                            forceRefresh: true
                        )
                    }
                }

                // 下滑时在常驻按钮背后淡入通透渐进式高斯模糊钟罩
                ProgressiveTopEdgeBlurView(
                    featherHeight: 54,
                    isVisible: scrollBarController.isScrolledPastTop
                )

                // 常驻悬浮毛玻璃胶囊栏（下滑全程保留，不隐藏留空）
                floatingGlassTopBar
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
            }
            .overlay(alignment: .bottom) {
                DockUnderlay(isVisible: !showcaseController.channels.isEmpty || !showcaseController.heroItems.isEmpty)
            }
            .onAppear {
                resolvedTopSafeInset = safeTop
                scrollBarController.headerHeight = 96
                scrollBarController.customRefreshControlOffset = safeTop + 50
                scrollBarController.disableSystemBottomEdgeEffect = true
                scrollBarController.disableRefreshControlOffset = false
                scrollBarController.forceExpanded = true
            }
        }
    }

    // MARK: - 顶部极简悬浮玻璃胶囊栏 & 共享菜单

    private func sourcePickerMenu(isNativeToolbar: Bool) -> some View {
        let onHeroBackdrop = !isNativeToolbar && !showcaseController.heroItems.isEmpty && !scrollBarController.isScrolledPastTop
        let palette = themePalette
        let fgColor: Color = onHeroBackdrop ? .white : palette.ink

        return Menu {
            Section("切换在线图源") {
                ForEach(store.enabledSources) { src in
                    Button {
                        guard store.selectedSourceID != src.id else { return }
                        store.selectedSourceID = src.id
                        ShowcaseHaptics.light()
                    } label: {
                        Label {
                            Text(src.name)
                        } icon: {
                            Image(
                                systemName: src.id == activeSource?.id
                                    ? "checkmark"
                                    : Self.sourceSymbolName(for: src.kind)
                            )
                        }
                    }
                }
            }

            Divider()

            Button {
                showingSourceManagerSheet = true
            } label: {
                Label("管理源站", systemImage: "puzzlepiece.extension")
            }
        } label: {
            if isNativeToolbar {
                HStack(spacing: 6) {
                    ShowcaseSourceBadgeIcon(kind: activeSource?.kind ?? .demo, size: 20)
                    Text(activeSource?.name ?? "选择图源")
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .opacity(0.75)
                }
                .padding(.horizontal, 2)
            } else {
                HStack(spacing: 7) {
                    ShowcaseSourceBadgeIcon(kind: activeSource?.kind ?? .demo, size: 22)

                    Text(activeSource?.name ?? "选择图源")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(fgColor)
                        .lineLimit(1)

                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(fgColor.opacity(0.78))
                }
                .padding(.leading, 7)
                .padding(.trailing, 12)
                .frame(height: 36)
                .showcaseFloatingPillSurface(onHeroBackdrop: onHeroBackdrop, palette: palette)
            }
        }
        .accessibilityLabel("当前图源 \(activeSource?.name ?? "无")，点击切换或管理源站")
    }

    private func moreOptionsMenu(isNativeToolbar: Bool) -> some View {
        let onHeroBackdrop = !isNativeToolbar && !showcaseController.heroItems.isEmpty && !scrollBarController.isScrolledPastTop
        let palette = themePalette
        let fgColor: Color = onHeroBackdrop ? .white : palette.ink

        return Menu {
            Section("发现页视图排布") {
                ForEach(DiscoverLayoutStyle.allCases) { style in
                    Button {
                        guard store.discoverLayoutStyle != style else { return }
                        withAnimation(.easeInOut(duration: 0.22)) {
                            store.discoverLayoutStyle = style
                        }
                        ShowcaseHaptics.light()
                    } label: {
                        Label {
                            Text(style.displayName)
                        } icon: {
                            Image(systemName: store.discoverLayoutStyle == style ? "checkmark" : style.iconName)
                        }
                    }
                }
            }

            Section("频道与源站") {
                Button {
                    Task {
                        await showcaseController.ensureLoaded(
                            source: activeSource,
                            store: store,
                            forceRefresh: true
                        )
                    }
                } label: {
                    Label("刷新全部频道", systemImage: "arrow.clockwise")
                }

                Button {
                    showingSourceManagerSheet = true
                } label: {
                    Label("管理源站", systemImage: "puzzlepiece.extension")
                }
            }

            Divider()

            Button {
                showingSettingsSheet = true
            } label: {
                Label("全局设置", systemImage: "gearshape")
            }
        } label: {
            if isNativeToolbar {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .bold))
            } else {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(fgColor)
                    .frame(width: 36, height: 36)
                    .showcaseFloatingCircleSurface(onHeroBackdrop: onHeroBackdrop, palette: palette)
            }
        }
        .accessibilityLabel("视图样式与更多选项")
    }

    private var floatingGlassTopBar: some View {
        let onHeroBackdrop = !showcaseController.heroItems.isEmpty && !scrollBarController.isScrolledPastTop
        let palette = themePalette
        let fgColor: Color = onHeroBackdrop ? .white : palette.ink

        return HStack(alignment: .center, spacing: 10) {
            sourcePickerMenu(isNativeToolbar: false)

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                NavigationLink(
                    destination: MangaSearchView(
                        initialQuery: "",
                        initialSourceID: activeSource?.id,
                        suggestedTags: suggestedSearchTags,
                        autoSubmit: false
                    )
                ) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(fgColor)
                        .frame(width: 36, height: 36)
                        .showcaseFloatingCircleSurface(onHeroBackdrop: onHeroBackdrop, palette: palette)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("搜索漫画")

                moreOptionsMenu(isNativeToolbar: false)
            }
        }
    }

    // MARK: - 细分题材速览区 & 空/加载状态

    private func extraCategoryExplorerSection(
        categories: [MangaCategoryOption],
        source: MangaSourceConfig
    ) -> some View {
        let palette = themePalette
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                Text("更多题材分区")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(palette.ink)
                Spacer()
                Text("共 \(categories.count) 个分区")
                    .font(.caption)
                    .foregroundStyle(palette.muted)
            }
            .padding(.horizontal, 16)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 9) {
                    ForEach(categories) { cat in
                        NavigationLink(
                            destination: DiscoverCategoryFullFeedView(
                                source: source,
                                category: cat,
                                initialItems: []
                            )
                        ) {
                            HStack(spacing: 5) {
                                Text(cat.title)
                                    .font(.system(size: 13, weight: .semibold))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .bold))
                                    .opacity(0.65)
                            }
                            .foregroundStyle(palette.ink)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .themeChipBackground(isSelected: false)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func showcaseLoadingSkeleton(safeTop: CGFloat, screenWidth: CGFloat) -> some View {
        let palette = themePalette
        return VStack(spacing: 22) {
            ZStack(alignment: .bottom) {
                Rectangle()
                    .fill(palette.surfaceSubtle)
                    .frame(width: screenWidth, height: 420 + safeTop)

                VStack(spacing: 12) {
                    ProgressView()
                        .scaleEffect(1.1)
                    Text("正在聚合「\(activeSource?.name ?? "在线源")」精选频道...")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.muted)
                }
                .padding(.bottom, 54)
            }
            .ignoresSafeArea(edges: .top)

            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 12) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(palette.surfaceSubtle)
                        .frame(width: 88, height: 18)
                        .padding(.horizontal, 16)

                    HStack(spacing: 12) {
                        ForEach(0..<3, id: \.self) { _ in
                            VStack(alignment: .leading, spacing: 6) {
                                RoundedRectangle(cornerRadius: palette.resolvedCoverRadius(defaultRadius: 10), style: .continuous)
                                    .fill(palette.surfaceSubtle)
                                    .frame(width: 112, height: 158)
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(palette.surfaceSubtle)
                                    .frame(width: 92, height: 12)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 0)
        }
    }

    private func showcaseErrorState(message: String, safeTop: CGFloat) -> some View {
        let palette = themePalette
        return VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 42))
                .foregroundStyle(.orange)
            Text("加载频道橱窗失败")
                .font(.headline)
                .foregroundStyle(palette.ink)
            Text(message)
                .font(.caption)
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Button {
                Task {
                    await showcaseController.ensureLoaded(
                        source: activeSource,
                        store: store,
                        forceRefresh: true
                    )
                }
            } label: {
                Label("重新加载", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .foregroundStyle(palette.onAccent)
                    .background(
                        RoundedRectangle(cornerRadius: palette.isArchive ? 4.5 : 12, style: .continuous)
                            .fill(palette.accent)
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(.top, safeTop + 44)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static func effectiveTopSafeInset(from geo: GeometryProxy) -> CGFloat {
        let direct = geo.safeAreaInsets.top
        if direct > 10 { return direct }
        #if canImport(UIKit)
        for scene in UIApplication.shared.connectedScenes {
            guard let ws = scene as? UIWindowScene else { continue }
            for win in ws.windows where win.isKeyWindow {
                if win.safeAreaInsets.top > 10 {
                    return win.safeAreaInsets.top
                }
            }
        }
        #endif
        return 54
    }

    fileprivate static func sourceSymbolName(for kind: MangaSourceKind) -> String {
        switch kind {
        case .jm: return "flame.fill"
        case .copyManga: return "books.vertical.fill"
        case .wnacg: return "sparkles"
        case .manhuagui: return "book.closed.fill"
        case .demo: return "star.fill"
        case .genericJSON: return "globe"
        case .webdav: return "externaldrive.connected.to.line.below"
        case .local: return "internaldrive.fill"
        }
    }
}

// MARK: - 1. 顶部全屏出血巨幕轮播组件（Stretchy Parallax + 双主题无断层溶底）

private struct ShowcaseHeroCarouselView: View {
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var store: AppStore

    let items: [Manga]
    @Binding var selection: Int
    let safeTopInset: CGFloat
    let containerWidth: CGFloat
    let usesNativeNavBar: Bool
    let onUserInteract: () -> Void

    private let baseVisibleHeight: CGFloat = 418

    var body: some View {
        let palette = AppTheme.palette(for: visualTheme)
        let isDark = (colorScheme == .dark)
        // 原生导航栏下，safeTopInset = 状态栏 + 导航栏高度，因此布局占位减去导航栏约 44pt 使总巨幕高度保持约 477pt 一致
        let layoutHeight: CGFloat = usesNativeNavBar ? 374 : (baseVisibleHeight + safeTopInset)
        let fullVisualHeight: CGFloat = usesNativeNavBar ? (layoutHeight + safeTopInset) : layoutHeight

        GeometryReader { geo in
            let pullDownOvershoot: CGFloat = usesNativeNavBar
                ? max(0, geo.frame(in: .global).minY - safeTopInset)
                : max(0, geo.frame(in: .named("showcase_scroll")).minY)
            let renderHeight = fullVisualHeight + pullDownOvershoot
            let verticalOffset = usesNativeNavBar
                ? -(safeTopInset + pullDownOvershoot)
                : -pullDownOvershoot

            ZStack(alignment: .bottom) {
                TabView(selection: $selection) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, manga in
                        ShowcaseHeroSlidePage(
                            manga: manga,
                            isSaved: store.isInBookshelf(manga),
                            palette: palette,
                            isDark: isDark,
                            width: max(1, containerWidth),
                            height: renderHeight
                        )
                        .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .frame(width: max(1, containerWidth), height: renderHeight)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { _ in
                            onUserInteract()
                        }
                )

                // 顶部轻暗晕（保护状态栏时间电量与悬浮玻璃胶囊在极亮白色封面上依然清晰晶莹）
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [
                            Color.black.opacity(isDark ? 0.48 : 0.36),
                            Color.black.opacity(0.14),
                            Color.clear
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: safeTopInset + (usesNativeNavBar ? 28 : 68))

                    Spacer(minLength: 0)
                }
                .allowsHitTesting(false)

                // 底部可点击分页圆点指示器（与参考图 2 一致）
                if items.count > 1 {
                    HStack(spacing: 7) {
                        ForEach(0..<items.count, id: \.self) { idx in
                            let active = (idx == selection)
                            Button {
                                onUserInteract()
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                                    selection = idx
                                }
                                ShowcaseHaptics.light()
                            } label: {
                                Capsule()
                                    .fill(
                                        active
                                            ? (isDark ? Color.white : palette.ink)
                                            : (isDark ? Color.white.opacity(0.32) : palette.ink.opacity(0.24))
                                    )
                                    .frame(width: active ? 16 : 6.5, height: 6.5)
                                    .animation(.spring(response: 0.28, dampingFraction: 0.82), value: selection)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.bottom, 12)
                }
            }
            .frame(width: max(1, containerWidth), height: renderHeight)
            .offset(y: verticalOffset)
        }
        .frame(height: layoutHeight)
    }
}

private struct ShowcaseHeroSlidePage: View {
    let manga: Manga
    let isSaved: Bool
    let palette: AppThemePalette
    let isDark: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        let meta = MangaTitleMetadataParser.parse(title: manga.title, author: manga.displayAuthor)
        let tags = MangaTitleMetadataParser.displayTags(for: manga, metadata: meta, limit: 3)
        let summaryLine = Self.resolveHeroSummary(manga: manga, meta: meta, tags: tags)
        let primaryTextColor: Color = isDark ? .white : palette.ink
        let secondaryTextColor: Color = isDark ? Color.white.opacity(0.80) : palette.muted

        NavigationLink(destination: MangaDetailView(manga: manga)) {
            ZStack(alignment: .bottom) {
                // 封面全画幅底层（先铺氛围模糊层防窄边，再铺高清主视觉）
                ZStack {
                    AsyncMangaCoverView(
                        urlString: manga.coverURL,
                        headers: manga.coverHeaders,
                        cornerRadius: 0
                    )
                    .frame(width: width, height: height)
                    .scaleEffect(1.08)
                    .blur(radius: 18)
                    .opacity(0.55)

                    AsyncMangaCoverView(
                        urlString: manga.coverURL,
                        headers: manga.coverHeaders,
                        cornerRadius: 0
                    )
                    .frame(width: width, height: height)
                }
                .frame(width: width, height: height)
                .clipped()

                // 底部多阶溶底渐变遮罩（深色融入炭黑背景，浅色融入暖米纸/纯白画布，零色差衔接下方泳道）
                LinearGradient(
                    stops: isDark
                        ? [
                            .init(color: Color.clear, location: 0.0),
                            .init(color: Color.black.opacity(0.28), location: 0.28),
                            .init(color: Color.black.opacity(0.76), location: 0.66),
                            .init(color: palette.canvas, location: 1.0),
                        ]
                        : [
                            .init(color: Color.clear, location: 0.0),
                            .init(color: palette.pageStart.opacity(0.25), location: 0.25),
                            .init(color: palette.pageStart.opacity(0.84), location: 0.64),
                            .init(color: palette.canvas, location: 1.0),
                        ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(width: width, height: height * 0.62)
                .allowsHitTesting(false)

                // 居中大标题 + 元信息行 + 双行看点摘要
                VStack(spacing: 8) {
                    Text(meta.cleanTitle)
                        .font(.system(size: 23, weight: .heavy))
                        .foregroundStyle(primaryTextColor)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .shadow(
                            color: isDark ? Color.black.opacity(0.45) : Color.white.opacity(0.65),
                            radius: 6,
                            y: 1
                        )
                        .padding(.horizontal, 24)

                    // 结构化微信息行：收藏/热度心标 · 状态 · 作者 · 代表标签
                    HStack(spacing: 6) {
                        HStack(spacing: 3) {
                            Image(systemName: isSaved ? "bookmark.fill" : "heart.fill")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(isSaved ? Color.orange : Color(red: 0.95, green: 0.28, blue: 0.34))
                            Text(isSaved ? "已收藏" : "精选推荐")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(primaryTextColor.opacity(0.92))
                        }

                        if !manga.statusText.isEmpty {
                            Text("·")
                                .foregroundStyle(secondaryTextColor.opacity(0.6))
                            Text(manga.statusText)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(secondaryTextColor)
                        }

                        let author = manga.displayAuthor.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !author.isEmpty && author != "佚名" && author != "未知作者" {
                            Text("·")
                                .foregroundStyle(secondaryTextColor.opacity(0.6))
                            Text(author)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(secondaryTextColor)
                                .lineLimit(1)
                        } else if let firstTag = tags.first {
                            Text("·")
                                .foregroundStyle(secondaryTextColor.opacity(0.6))
                            Text(firstTag)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(secondaryTextColor)
                                .lineLimit(1)
                        }
                    }
                    .font(.caption)
                    .padding(.horizontal, 24)

                    Text(summaryLine)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(secondaryTextColor.opacity(0.92))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .lineSpacing(2)
                        .padding(.horizontal, 28)
                }
                .padding(.bottom, 34)
            }
            .frame(width: width, height: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func resolveHeroSummary(manga: Manga, meta: MangaTitleMetadata, tags: [String]) -> String {
        let trimmed = manga.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        var segments: [String] = []
        var usedTokens = Set<String>()
        if let group = meta.groupName?.trimmingCharacters(in: .whitespacesAndNewlines), !group.isEmpty {
            usedTokens.insert(group.lowercased())
            segments.append("社团/汉化：\(group)")
        }
        let uniqueBadges = meta.extractedBadges
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && usedTokens.insert($0.lowercased()).inserted }
            .prefix(2)
        if !uniqueBadges.isEmpty {
            segments.append(uniqueBadges.joined(separator: " · "))
        }
        let uniqueTags = tags
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && usedTokens.insert($0.lowercased()).inserted }
        if !uniqueTags.isEmpty {
            segments.append("标签：\(uniqueTags.joined(separator: " / "))")
        }
        if segments.isEmpty {
            return "轻触海报进入详情页查看完整简介与全部章节列表"
        }
        return segments.joined(separator: " · ")
    }
}

// MARK: - 2. 单条横向频道泳道组件（如「热门」「最新」「韩漫」 + 右侧「更多 >」）

private struct ShowcaseChannelShelfRow: View {
    @Environment(\.appVisualTheme) private var visualTheme

    let section: ShowcaseChannelSection
    let source: MangaSourceConfig?
    @ObservedObject var store: AppStore

    private let cardWidth: CGFloat = 112
    private let cardHeight: CGFloat = 158

    var body: some View {
        let palette = AppTheme.palette(for: visualTheme)
        let coverRadius = palette.resolvedCoverRadius(defaultRadius: 10)

        VStack(alignment: .leading, spacing: 11) {
            // 泳道标题栏：左侧粗体栏目标题 + 右侧「更多 >」推入独立二级全量列表页
            HStack(alignment: .firstTextBaseline) {
                Text(section.displayTitle)
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(palette.ink)

                Spacer()

                if let source {
                    NavigationLink(
                        destination: DiscoverCategoryFullFeedView(
                            source: source,
                            category: section.category,
                            initialItems: section.items
                        )
                    ) {
                        HStack(spacing: 3) {
                            Text("更多")
                                .font(.system(size: 13, weight: .semibold))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(palette.muted)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)

            // 横向滚动海报轨
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(section.items.prefix(15)) { manga in
                        let meta = MangaTitleMetadataParser.parse(title: manga.title, author: manga.displayAuthor)
                        let progress = store.progress(for: manga)
                        let isSaved = store.isInBookshelf(manga)

                        NavigationLink(destination: MangaDetailView(manga: manga)) {
                            VStack(alignment: .leading, spacing: 7) {
                                AsyncMangaCoverView(
                                    urlString: manga.coverURL,
                                    headers: manga.coverHeaders,
                                    cornerRadius: 10
                                )
                                .frame(width: cardWidth, height: cardHeight)
                                .overlay(alignment: .topTrailing) {
                                    if isSaved {
                                        Image(systemName: "bookmark.fill")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(5)
                                            .background(Color.orange.opacity(0.92), in: Circle())
                                            .padding(5)
                                    }
                                }
                                .overlay(alignment: .bottomLeading) {
                                    if let progress {
                                        Text("P\(progress.pageIndex + 1)")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5.5)
                                            .padding(.vertical, 2)
                                            .background(Color.black.opacity(0.68), in: Capsule())
                                            .padding(5)
                                    }
                                }
                                .overlay(
                                    RoundedRectangle(cornerRadius: coverRadius, style: .continuous)
                                        .strokeBorder(
                                            palette.isArchive ? palette.hairline : Color.primary.opacity(0.08),
                                            lineWidth: 0.65
                                        )
                                )
                                .shadow(
                                    color: Color.black.opacity(palette.isArchive ? 0.04 : 0.12),
                                    radius: 5,
                                    y: 2.5
                                )

                                Text(meta.cleanTitle)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(palette.ink)
                                    .lineLimit(1)
                                    .frame(width: cardWidth, alignment: .leading)
                            }
                            .frame(width: cardWidth)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 2)
                .showcaseScrollTargetLayout()
            }
            .showcaseViewAlignedBehavior()
        }
    }
}

// MARK: - 3. 点击「更多 >」推入的独立二级全量列表页（保留原翻页 / 跳页 / 排布切换，左滑秒回橱窗）

struct DiscoverCategoryFullFeedView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.appVisualTheme) private var visualTheme

    let source: MangaSourceConfig
    let category: MangaCategoryOption
    let initialItems: [Manga]

    @State private var mangas: [Manga] = []
    @State private var currentPage: Int = 1
    @State private var totalPages: Int?
    @State private var canLoadMore: Bool = true
    @State private var isLoading: Bool = false
    @State private var isLoadingMore: Bool = false
    @State private var errorMessage: String?

    @State private var showingJumpSheet: Bool = false
    @State private var jumpTargetPageInput: String = "1"

    private var themePalette: AppThemePalette {
        AppTheme.palette(for: visualTheme)
    }

    private var availableSubStyles: [DiscoverLayoutStyle] {
        DiscoverLayoutStyle.allCases.filter { $0 != .immersiveShowcase }
    }

    private var isMixedCategoryFeed: Bool {
        let id = category.id
        if id.isEmpty || id.hasPrefix("0:") || id == "0" || id == "all" {
            return true
        }
        let mixedKeywords = ["最新", "排行", "全部", "热门", "人气", "精选"]
        return mixedKeywords.contains { category.title.contains($0) }
    }

    private var sourcePageSizeDescription: String {
        switch source.kind {
        case .copyManga, .manhuagui, .jm, .wnacg:
            return "\(UniformPaginator.defaultPageSize) 部/页"
        default:
            return ""
        }
    }

    var body: some View {
        ScrollViewReader { scrollProxy in
            Group {
                if isLoading && mangas.isEmpty {
                    ProgressView("正在加载「\(category.title)」第 \(currentPage) 页...")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage, mangas.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.largeTitle)
                            .foregroundStyle(.orange)
                        Text("加载失败")
                            .font(.headline)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button("重试") {
                            Task { await loadPage(1, resetCache: true, scrollProxy: scrollProxy) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        Color.clear
                            .frame(height: 0)
                            .id("category_feed_top_anchor")

                        DiscoverLayoutCollectionView(
                            style: store.discoverCategoryFeedLayoutStyle,
                            mangas: mangas,
                            store: store,
                            isMixedCategoryFeed: isMixedCategoryFeed
                        ) { manga in
                            if store.discoverPaginationMode == .infiniteScroll,
                               manga.id == mangas.last?.id,
                               canLoadMore,
                               !isLoadingMore {
                                Task { await loadNextInfinitePage() }
                            }
                        }

                        categoryPaginationBar(scrollProxy: scrollProxy)
                    }
                    .compatTopScrollEdgeSoftEffect()
                    .compatBottomScrollEdgeHidden(true)
                    .refreshable {
                        await loadPage(1, resetCache: true, scrollProxy: scrollProxy)
                    }
                }
            }
            .overlay(alignment: .bottom) {
                DockUnderlay(isVisible: !mangas.isEmpty)
            }
            .background(ArchivePageBackground(showHeaderDiagram: false))
            .navigationTitle(category.title)
            .navigationBarTitleDisplayMode(.inline)
            .compatNavigationBarHidden(false)
            .compatSplitTrailingToolbar(
                first: {
                    Button {
                        jumpTargetPageInput = "\(currentPage)"
                        showingJumpSheet = true
                    } label: {
                        if AppDesignStyle.usesLiquidGlass {
                            Text("P.\(currentPage)")
                                .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                                .padding(.horizontal, 4)
                        } else {
                            Text("P.\(currentPage)")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .themeChipBackground(isSelected: false)
                        }
                    }
                    .accessibilityLabel("当前第 \(currentPage) 页，点击跳页")
                },
                second: {
                    Menu {
                        Section("本页视图排布") {
                            ForEach(availableSubStyles) { style in
                                Button {
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        store.discoverCategoryFeedLayoutStyle = style
                                    }
                                    ShowcaseHaptics.light()
                                } label: {
                                    Label {
                                        Text(style.displayName)
                                    } icon: {
                                        Image(systemName: store.discoverCategoryFeedLayoutStyle == style ? "checkmark" : style.iconName)
                                    }
                                }
                            }
                        }

                        Section("翻页模式") {
                            ForEach(DiscoverPaginationMode.allCases) { mode in
                                Button {
                                    store.discoverPaginationMode = mode
                                } label: {
                                    Label {
                                        Text(mode.displayName)
                                    } icon: {
                                        Image(systemName: store.discoverPaginationMode == mode ? "checkmark" : mode.iconName)
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: store.discoverCategoryFeedLayoutStyle.iconName)
                            .font(.system(size: 15, weight: .semibold))
                    }
                    .accessibilityLabel("切换本页排布与翻页模式")
                }
            )
            .sheet(isPresented: $showingJumpSheet) {
                categoryJumpSheet(scrollProxy: scrollProxy)
            }
            .task {
                guard mangas.isEmpty else { return }
                if !initialItems.isEmpty {
                    mangas = initialItems
                    currentPage = 1
                    canLoadMore = initialItems.count >= UniformPaginator.defaultPageSize || source.kind == .genericJSON
                    // 后台静默补全总页数元数据，首屏零等待直出
                    Task { await refreshFirstPageMetadataSilently() }
                } else {
                    await loadPage(1, resetCache: false, scrollProxy: nil)
                }
            }
        }
    }

    @ViewBuilder
    private func categoryPaginationBar(scrollProxy: ScrollViewProxy) -> some View {
        let palette = themePalette
        VStack(spacing: 12) {
            if isLoadingMore {
                ProgressView("正在载入下一页...")
                    .padding(.vertical, 8)
            }

            HStack(spacing: 12) {
                Button {
                    Task { await loadPage(currentPage - 1, resetCache: false, scrollProxy: scrollProxy) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("上一页")
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .foregroundStyle(currentPage > 1 ? palette.ink : palette.muted.opacity(0.45))
                    .themeChipBackground(isSelected: false)
                    .opacity(currentPage > 1 ? 1.0 : 0.55)
                }
                .buttonStyle(.plain)
                .disabled(currentPage <= 1 || isLoading || isLoadingMore)

                Button {
                    jumpTargetPageInput = "\(currentPage)"
                    showingJumpSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Text("第 \(currentPage) 页")
                            .font(.subheadline.weight(.bold))
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption2.weight(.bold))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .foregroundStyle(palette.accent)
                    .themeChipBackground(isSelected: true, subtleSelection: true)
                }
                .buttonStyle(.plain)

                Button {
                    if store.discoverPaginationMode == .pageByPage {
                        Task { await loadPage(currentPage + 1, resetCache: false, scrollProxy: scrollProxy) }
                    } else {
                        Task { await loadNextInfinitePage() }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(store.discoverPaginationMode == .pageByPage ? "下一页" : "加载更多")
                        Image(systemName: "chevron.right")
                    }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .foregroundStyle(canLoadMore ? palette.onAccent : palette.muted.opacity(0.45))
                    .themeChipBackground(isSelected: canLoadMore)
                    .opacity(canLoadMore ? 1.0 : 0.55)
                }
                .buttonStyle(.plain)
                .disabled(!canLoadMore || isLoading || isLoadingMore)
            }

            HStack(spacing: 8) {
                Text(source.name)
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.surfaceSubtle, in: RoundedRectangle(cornerRadius: 4))

                let totalText = totalPages.map { "共 \($0) 页 · " } ?? ""
                Text("\(totalText)点击页码快速跳页")
                    .font(.caption2)
                    .foregroundStyle(palette.muted)

                Spacer(minLength: 6)

                Button {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        scrollProxy.scrollTo("category_feed_top_anchor", anchor: .top)
                    }
                    ShowcaseHaptics.light()
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "arrow.up")
                        Text("回顶部")
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.accent)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 24)
        }
        .padding(.vertical, 16)
        .padding(.bottom, AppDesignStyle.usesLiquidGlass ? 20 : 8)
    }

    private func categoryJumpSheet(scrollProxy: ScrollViewProxy) -> some View {
        let palette = themePalette
        return CompatNavigationContainer {
            VStack(spacing: 22) {
                VStack(spacing: 6) {
                    Text("跳转到指定页")
                        .font(.title3.weight(.bold))
                    let totalSuffix = totalPages.map { " · 共 \($0) 页" } ?? ""
                    let sizeSuffix = sourcePageSizeDescription.isEmpty ? "" : " (\(sourcePageSizeDescription))"
                    Text("\(source.name) · \(category.title) · 当前第 \(currentPage) 页\(totalSuffix)\(sizeSuffix)")
                        .font(.caption)
                        .foregroundStyle(palette.muted)
                }
                .padding(.top, 12)

                HStack(spacing: 14) {
                    Button {
                        if let num = Int(jumpTargetPageInput), num > 1 {
                            jumpTargetPageInput = "\(num - 1)"
                            ShowcaseHaptics.light()
                        }
                    } label: {
                        Image(systemName: "minus.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(palette.accent)
                    }
                    .buttonStyle(.plain)

                    HStack {
                        Text("第")
                            .foregroundStyle(palette.muted)
                        TextField("页码", text: $jumpTargetPageInput)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.center)
                            .font(.title2.weight(.bold).monospacedDigit())
                            .frame(width: 80)
                        Text("页")
                            .foregroundStyle(palette.muted)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .themeCardPanel(defaultCornerRadius: 12)

                    Button {
                        let num = Int(jumpTargetPageInput) ?? currentPage
                        jumpTargetPageInput = "\(num + 1)"
                        ShowcaseHaptics.light()
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 32))
                            .foregroundStyle(palette.accent)
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 8) {
                    ForEach([-10, -5, -1, 1, 5, 10], id: \.self) { delta in
                        Button(delta > 0 ? "+\(delta)" : "\(delta)") {
                            let cur = Int(jumpTargetPageInput) ?? currentPage
                            jumpTargetPageInput = "\(max(1, cur + delta))"
                            ShowcaseHaptics.light()
                        }
                        .buttonStyle(.bordered)
                        .font(.caption.weight(.medium))
                    }
                }

                Spacer()

                VStack(spacing: 12) {
                    Button {
                        let target = max(1, Int(jumpTargetPageInput.trimmingCharacters(in: .whitespacesAndNewlines)) ?? currentPage)
                        showingJumpSheet = false
                        Task {
                            await loadPage(target, resetCache: false, scrollProxy: scrollProxy)
                        }
                    } label: {
                        Text("立即跳转至该页")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(
                                RoundedRectangle(cornerRadius: palette.isArchive ? 4.5 : 14, style: .continuous)
                                    .fill(palette.accent)
                            )
                            .foregroundStyle(palette.onAccent)
                    }
                    .buttonStyle(.plain)

                    Button("取消") {
                        showingJumpSheet = false
                    }
                    .font(.subheadline)
                    .foregroundStyle(palette.muted)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
            }
            .background(ArchivePageBackground(showHeaderDiagram: false))
            .environment(\.appVisualTheme, visualTheme)
            .compatPresentationDetentsHeight(340)
            .compatPresentationDragIndicatorVisible()
        }
    }

    // MARK: - 二级页数据请求逻辑

    private func refreshFirstPageMetadataSilently() async {
        guard let adapter = store.adapter(for: source.id) else { return }
        if let res = try? await fetchCategoryPaged(adapter: adapter, page: 1) {
            if let total = res.totalPages {
                totalPages = total
            }
            if let hasMore = res.hasMore {
                canLoadMore = hasMore
            }
        }
    }

    private func loadPage(_ targetPage: Int, resetCache: Bool, scrollProxy: ScrollViewProxy?) async {
        guard targetPage >= 1, !isLoading,
              let adapter = store.adapter(for: source.id) else {
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            if resetCache {
                await adapter.resetPaginationCache(scope: .explore)
            }
            let result = try await fetchCategoryPaged(adapter: adapter, page: targetPage)
            guard !Task.isCancelled else { return }
            if result.items.isEmpty && targetPage > 1 {
                canLoadMore = false
                return
            }
            mangas = result.items
            currentPage = targetPage
            if let total = result.totalPages {
                totalPages = max(total, targetPage)
            }
            canLoadMore = result.hasMore ?? (result.items.count >= UniformPaginator.defaultPageSize)
            if let scrollProxy {
                withAnimation(.easeInOut(duration: 0.25)) {
                    scrollProxy.scrollTo("category_feed_top_anchor", anchor: .top)
                }
            }
            ShowcaseHaptics.light()
        } catch is CancellationError {
            return
        } catch {
            if mangas.isEmpty {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loadNextInfinitePage() async {
        guard !isLoading, !isLoadingMore, canLoadMore,
              let adapter = store.adapter(for: source.id) else {
            return
        }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let nextPage = currentPage + 1

        do {
            let result = try await fetchCategoryPaged(adapter: adapter, page: nextPage)
            guard !Task.isCancelled else { return }
            if result.items.isEmpty {
                canLoadMore = false
                return
            }
            var seen = Set(mangas.map(\.compositeKey))
            let unique = result.items.filter { seen.insert($0.compositeKey).inserted }
            if unique.isEmpty {
                canLoadMore = false
            } else {
                mangas.append(contentsOf: unique)
                currentPage = nextPage
                if let total = result.totalPages {
                    totalPages = max(total, nextPage)
                }
                canLoadMore = result.hasMore ?? (result.items.count >= UniformPaginator.defaultPageSize)
            }
        } catch {
            canLoadMore = false
        }
    }

    private func fetchCategoryPaged(adapter: any MangaSourceProtocol, page: Int) async throws -> MangaPagedResult {
        if category.id.isEmpty {
            return try await adapter.fetchPopularPaged(page: page)
        }
        return try await adapter.fetchPopularPaged(category: category.id, page: page)
    }
}

// MARK: - 辅助徽标与跨版本玻璃修饰符

private struct ShowcaseSourceBadgeIcon: View {
    let kind: MangaSourceKind
    var size: CGFloat = 22

    private var badgeColor: Color {
        switch kind {
        case .jm: return Color(red: 0.94, green: 0.48, blue: 0.14)
        case .copyManga: return Color(red: 0.88, green: 0.26, blue: 0.30)
        case .wnacg: return Color(red: 0.52, green: 0.34, blue: 0.86)
        case .manhuagui: return Color(red: 0.16, green: 0.62, blue: 0.54)
        case .demo: return Color.blue
        case .genericJSON: return Color.indigo
        case .webdav: return Color.teal
        case .local: return Color.gray
        }
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(badgeColor)
                .frame(width: size, height: size)

            Image(systemName: DiscoverImmersiveShowcaseView.sourceSymbolName(for: kind))
                .font(.system(size: size * 0.48, weight: .bold))
                .foregroundStyle(.white)
        }
    }
}

private enum ShowcaseHaptics {
    static func light() {
        #if canImport(UIKit)
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
        #endif
    }
}

private extension View {
    @ViewBuilder
    func showcaseFloatingPillSurface(onHeroBackdrop: Bool, palette: AppThemePalette) -> some View {
        if AppDesignStyle.usesLiquidGlass {
            self.liquidGlassCapsule(
                interactive: true,
                tint: onHeroBackdrop ? Color.black.opacity(0.22) : nil
            )
        } else if onHeroBackdrop {
            self
                .background(
                    ZStack {
                        Capsule().fill(Material.ultraThin)
                        Capsule().fill(Color.black.opacity(0.32))
                    }
                )
                .overlay(
                    Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
                )
                .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
        } else {
            self
                .background(
                    Capsule().fill(palette.isArchive ? palette.surface : palette.surfaceSubtle)
                )
                .overlay(
                    Capsule().strokeBorder(palette.hairline, lineWidth: 0.7)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 6, y: 2)
        }
    }

    @ViewBuilder
    func showcaseFloatingCircleSurface(onHeroBackdrop: Bool, palette: AppThemePalette) -> some View {
        if AppDesignStyle.usesLiquidGlass {
            self.liquidGlassCircle(
                interactive: true,
                tint: onHeroBackdrop ? Color.black.opacity(0.22) : nil
            )
        } else if onHeroBackdrop {
            self
                .background(
                    ZStack {
                        Circle().fill(Material.ultraThin)
                        Circle().fill(Color.black.opacity(0.32))
                    }
                )
                .overlay(
                    Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6)
                )
                .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
        } else {
            self
                .background(
                    Circle().fill(palette.isArchive ? palette.surface : palette.surfaceSubtle)
                )
                .overlay(
                    Circle().strokeBorder(palette.hairline, lineWidth: 0.7)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 6, y: 2)
        }
    }

    @ViewBuilder
    func showcaseScrollTargetLayout() -> some View {
        if #available(iOS 17.0, *) {
            self.scrollTargetLayout()
        } else {
            self
        }
    }

    @ViewBuilder
    func showcaseViewAlignedBehavior() -> some View {
        if #available(iOS 17.0, *) {
            self.scrollTargetBehavior(.viewAligned)
        } else {
            self
        }
    }
}
