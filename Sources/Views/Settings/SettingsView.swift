import SwiftUI

/// 全局设置页（默认超分管线、翻页特效、缓存管理、开源许可说明）
public struct SettingsView: View {
    public var embeddedInNavigation: Bool = false

    @EnvironmentObject private var store: AppStore
    @ObservedObject private var downloadManager = OfflineDownloadManager.shared
    @ObservedObject private var localLibrary = LocalMangaLibraryManager.shared
    @ObservedObject private var wifiTransfer = WifiTransferManager.shared
    @ObservedObject private var translationManager = MangaTranslationManager.shared

    @State private var cacheSizeText = "计算中..."
    @State private var offlineSizeText = "0.0 MB"
    @State private var showingClearAlert = false

    public init(embeddedInNavigation: Bool = false) {
        self.embeddedInNavigation = embeddedInNavigation
    }

    public var body: some View {
        if embeddedInNavigation {
            settingsFormContent
                .navigationBarTitleDisplayMode(.inline)
                .compatNavigationBarHidden(false)
        } else {
            CompatNavigationContainer {
                settingsFormContent
            }
        }
    }

    private var settingsFormContent: some View {
            Form {
                Section {
                    HStack(spacing: 16) {
                        Image("AppLogo")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 64, height: 64)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .shadow(color: .black.opacity(0.12), radius: 6, x: 0, y: 3)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("FirstLove")
                                .font(.headline.weight(.bold))
                            Text("版本 1.0.0 · 双核 AI 超分引擎")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Picker("软件外观", selection: $store.appColorScheme) {
                        ForEach(AppColorSchemePreference.allCases) { mode in
                            Text(mode.shortName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("外观与主题")
                } footer: {
                    Text("可全局指定软件使用浅色、深色或跟随系统自动切换；阅读器内纸张背景仍可独立调节。")
                }

                Section {
                    NavigationLink {
                        SourceManagementView(embeddedInNavigation: true)
                    } label: {
                        HStack {
                            Label("在线源管理", systemImage: "network")
                            Spacer()
                            Text("\(store.enabledSources.count) 个已启用")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("在线图源")
                } footer: {
                    Text("配置启用的漫画图源、重置优选镜像节点缓存或添加自定义 JSON 在线源。")
                }

                Section {
                    NavigationLink {
                        TranslationSettingsView(embeddedInNavigation: true)
                    } label: {
                        HStack {
                            Label("漫画翻译", systemImage: "character.bubble")
                            Spacer()
                            Text(translationManager.config.activeEngineSummary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                } header: {
                    Text("生肉翻译")
                } footer: {
                    Text("支持免费离线翻译（iOS 18+）、免 Key 在线翻译，以及 Gemini / 智谱 / DeepSeek 等 AI 大模型语境意译。")
                }

                Section {
                    Toggle("启用 AI 画质增强（会有额外功耗）", isOn: $store.enableImageUpscaler)

                    if store.enableImageUpscaler {
                        Picker("预设模式 (引擎)", selection: $store.upscalerConfig.model) {
                            ForEach(ImageUpscalerModel.allCases) { model in
                                Text(model.displayName).tag(model)
                            }
                        }
                        .pickerStyle(.segmented)

                        switch store.upscalerConfig.model {
                        case .anime4k:
                            Picker("Anime4K 预设模式", selection: $store.upscalerConfig.anime4k.preset) {
                                ForEach(Anime4kPreset.allCases) { preset in
                                    Text(preset.displayName).tag(preset)
                                }
                            }
                            Toggle("细化线条 (Anime4K_Thin_HQ)", isOn: $store.upscalerConfig.anime4k.thinLines)
                            Toggle("线条加黑 (Anime4K_Darken_HQ)", isOn: $store.upscalerConfig.anime4k.darkenLines)
                        case .anime4kCoreML:
                            Picker("Anime4K AI 模型", selection: $store.upscalerConfig.anime4kCoreML) {
                                ForEach(Anime4kCoreMLModel.allCases) { model in
                                    Text(model.displayName).tag(model)
                                }
                            }
                        case .waifu2x:
                            Picker("Waifu2x 预设模型", selection: $store.upscalerConfig.waifu2x) {
                                ForEach(Waifu2xModel.allCases) { model in
                                    Text(model.displayName).tag(model)
                                }
                            }
                        }

                        Picker("高清原图自动跳过", selection: $store.upscalerConfig.smartSkipMinWidth) {
                            ForEach(UpscalerSmartSkipThreshold.allCases) { threshold in
                                Text(threshold.displayName).tag(threshold.rawValue)
                            }
                        }

                        Toggle("增强后平滑淡入", isOn: $store.transitionAfterImageUpscaled)
                        Toggle("解除超分尺寸限制（慎用）", isOn: $store.upscalerConfig.bypassSizeLimit)
                    }
                } header: {
                    Text("画质增强 - 全局配置")
                } footer: {
                    if store.upscalerConfig.bypassSizeLimit {
                        Text("已解除 4800 万输出像素限制，极端巨图或 4x 模式可能导致内存飙升或闪退；Anime4K 超长条漫已支持自动分条无缝拼接。")
                    } else {
                        Text("默认采用 4800 万输出像素智能保护（等价 2x 12M 输入 / 4x 3M 输入）；Anime4K 超长单边自动分条拼接，可按宽度自动跳过高清原图。")
                    }
                }

                Section("浏览与视图排布") {
                    Picker("发现页默认浏览模式", selection: $store.discoverPaginationMode) {
                        ForEach(DiscoverPaginationMode.allCases) { mode in
                            Label(mode.displayName, systemImage: mode.iconName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("发现页默认视图排布", selection: $store.discoverLayoutStyle) {
                        ForEach(DiscoverLayoutStyle.allCases) { style in
                            Label(style.displayName, systemImage: style.iconName).tag(style)
                        }
                    }

                    Picker("书架默认视图排布", selection: $store.bookshelfLayoutStyle) {
                        ForEach(BookshelfLayoutStyle.allCases) { style in
                            Label(style.displayName, systemImage: style.iconName).tag(style)
                        }
                    }

                    Picker("书架默认排序方式", selection: $store.bookshelfSortOrder) {
                        ForEach(BookshelfSortOrder.allCases) { order in
                            Label(order.displayName, systemImage: order.iconName).tag(order)
                        }
                    }
                }

                Section {
                    Toggle("智能排版 (韩漫条漫 / 日漫翻页)", isOn: $store.autoDetectMangaLayout)

                    Picker(store.autoDetectMangaLayout ? "未识别漫画排版" : "默认排版方式", selection: $store.readerLayoutMode) {
                        ForEach(ReaderLayoutMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    if store.autoDetectMangaLayout || store.readerLayoutMode == .verticalWebtoon {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text("条漫页面上下间距")
                                    .font(.body)
                                Spacer()
                                Text(store.webtoonPageSpacing == 0 ? "0 pt（无缝）" : "\(store.webtoonPageSpacing) pt")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(store.webtoonPageSpacing == 0 ? Color.secondary : Color.accentColor)
                                if store.webtoonPageSpacing > 0 {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            store.webtoonPageSpacing = 0
                                        }
                                        #if canImport(UIKit)
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        #endif
                                    } label: {
                                        Text("归零")
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            Slider(
                                value: Binding(
                                    get: { Double(store.webtoonPageSpacing) },
                                    set: { store.webtoonPageSpacing = Int($0.rounded()) }
                                ),
                                in: 0...80,
                                step: 1
                            )
                        }
                        .padding(.vertical, 2)
                    }

                    Picker("默认翻页特效", selection: $store.pageTurningEffect) {
                        ForEach(PageTurningEffect.allCases) { effect in
                            Text(effect.displayName).tag(effect)
                        }
                    }

                    Picker("阅读进度条样式", selection: $store.readerProgressStyle) {
                        ForEach(ReaderProgressStyle.allCases) { style in
                            Label(style.displayName, systemImage: style.iconName).tag(style)
                        }
                    }

                    Toggle("隐藏控制栏时显示极简进度", isOn: $store.showAmbientProgressInReader)
                    Toggle("横屏 / iPad 自动双页对开", isOn: $store.enableLandscapeDoublePage)
                    if store.enableLandscapeDoublePage {
                        Toggle("双页模式封面单独成页", isOn: $store.isolateCoverInDoublePage)
                    }
                    Toggle("点击画面两侧翻页", isOn: $store.enableTapPageTurn)
                    if store.enableTapPageTurn {
                        Toggle("翻转点击翻页方向", isOn: $store.invertTapPageTurn)
                    }
                    Toggle("右向左滑动退出漫画", isOn: $store.enableEdgeSwipeDismiss)
                    Toggle("翻页音效与轻触震动", isOn: $store.pageTurnSoundEnabled)
                    Toggle("仿真卷页书脊立体中缝阴影", isOn: $store.showSpineShadowInCurl)
                } header: {
                    Text("阅读排版与翻页特效")
                } footer: {
                    if store.autoDetectMangaLayout {
                        Text("已开启智能排版：遇到韩漫/Webtoon 自动切换为长图无限滚动（条漫），遇到日漫自动切换为从右向左日漫翻页；亦可在阅读器中为每部漫画单独指定。")
                    } else {
                        Text("已关闭智能排版：所有漫画统一采用上方指定的默认排版方式。")
                    }
                }

                Section("阅读背景与拟真纸质") {
                    Picker("默认背景模式", selection: $store.preferredReaderBackground) {
                        ForEach(ReaderBackground.allCases) { mode in
                            Label(mode.title, systemImage: mode.systemIcon).tag(mode)
                        }
                    }

                    if store.preferredReaderBackground == .texture {
                        Picker("默认纸张材质", selection: $store.readerTextureType) {
                            ForEach(ReaderTextureType.allCases) { item in
                                Text(item.displayName).tag(item)
                            }
                        }

                        Picker("纹理作用目标", selection: $store.readerTextureTarget) {
                            ForEach(ReaderTextureTarget.allCases) { target in
                                Label(target.displayName, systemImage: target.systemIcon).tag(target)
                            }
                        }

                        if store.readerTextureTarget == .imageOnly {
                            Picker("四周拼接背景", selection: $store.readerImageOnlyBackdrop) {
                                ForEach(ReaderImageOnlyBackdrop.allCases) { backdrop in
                                    Label(backdrop.title, systemImage: backdrop.systemIcon).tag(backdrop)
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("纸质透光与纤维浓度")
                                Spacer()
                                Text("\(Int(store.readerTextureOpacity * 100))%")
                                    .foregroundStyle(.secondary)
                            }
                            Slider(
                                value: $store.readerTextureOpacity,
                                in: 0.1...1.0,
                                step: 0.05
                            )
                        }

                        if !store.readerTextureType.usesOriginalAspectFillOverlay {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("纸张着色浓度")
                                    Spacer()
                                    Text("\(Int((store.readerTextureTintOpacity * 100).rounded()))%")
                                        .foregroundStyle(.secondary)
                                }
                                Slider(
                                    value: $store.readerTextureTintOpacity,
                                    in: 0.0...1.0,
                                    step: 0.05
                                )
                            }
                        }

                        if store.readerTextureType.usesFineTilePattern {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("纸张颗粒数量")
                                    Spacer()
                                    Text("\(Int((store.readerClassicGrainDensity * 100).rounded()))%")
                                        .foregroundStyle(.secondary)
                                }
                                Slider(
                                    value: $store.readerClassicGrainDensity,
                                    in: 0.1...1.0,
                                    step: 0.05
                                )
                            }
                        }
                    }

                    Toggle("书脊中缝立体阴影", isOn: $store.showSpineShadowInCurl)
                    Toggle("书脊中缝细分割线", isOn: $store.showSpineDividingLine)
                }

                Section {
                    Picker("页面预载入策略", selection: $store.readerPreloadMode) {
                        ForEach(ReaderPreloadMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    if store.readerPreloadMode.isEnabled {
                        Toggle("空闲预热下一页 AI 超分", isOn: $store.enableUpscalerPreload)
                        Toggle("章末自动预载下一话", isOn: $store.preloadNextChapter)
                    }
                } header: {
                    Text("阅读预载入与性能")
                } footer: {
                    if store.readerPreloadMode.isEnabled {
                        Text("顺读方向自动预下载临近页面以消除翻页等待；启用 AI 画质增强时会在当前页渲染完成后静默预热下一页。低电量、机身过热或内存紧张时将自动暂停后台超分预热。")
                    } else {
                        Text("已关闭预载入：仅在翻到对应页时才发起下载与超分，最省流量与电量。")
                    }
                }

                Section {
                    NavigationLink {
                        LocalLibraryView()
                    } label: {
                        HStack {
                            Label("本地漫画库 (CBZ / ZIP / PDF)", systemImage: "doc.zipper")
                            Spacer()
                            if !localLibrary.records.isEmpty {
                                Text("\(localLibrary.records.count) 部 · \(OfflineDownloadManager.formatBytes(localLibrary.totalDiskSizeBytes()))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("导入")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    NavigationLink {
                        WifiTransferView(embeddedInNavigation: true)
                    } label: {
                        HStack {
                            Label("WiFi 局域网传书", systemImage: "wifi")
                            Spacer()
                            if let url = wifiTransfer.serverURLString {
                                Text(url.replacingOccurrences(of: "http://", with: ""))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.green)
                            } else {
                                Text("浏览器管理")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    NavigationLink {
                        OfflineDownloadsView()
                    } label: {
                        HStack {
                            Label("离线缓存漫画", systemImage: "arrow.down.circle")
                            Spacer()
                            if downloadManager.totalActiveDownloadCount > 0 {
                                Text("下载中 \(downloadManager.totalActiveDownloadCount)")
                                    .font(.caption)
                                    .foregroundStyle(Color.accentColor)
                            } else if downloadManager.totalDownloadedChapterCount > 0 {
                                Text("\(downloadManager.totalDownloadedChapterCount) 话 · \(offlineSizeText)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("暂无")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    HStack {
                        Text("临时浏览图片缓存")
                        Spacer()
                        Text(cacheSizeText)
                            .foregroundStyle(.secondary)
                    }

                    Button(role: .destructive) {
                        showingClearAlert = true
                    } label: {
                        Text("清理临时图片与超分管线缓存")
                    }
                } header: {
                    Text("存储与显存缓存")
                } footer: {
                    Text("离线缓存漫画独立存储在永久目录中，清理临时浏览缓存不会影响已下载的离线章节。")
                }
            }
            .navigationTitle("设置")
            .task {
                await refreshCacheSize()
            }
            .onChange(of: downloadManager.totalDownloadedChapterCount) { _ in
                Task { await refreshCacheSize() }
            }
            .alert("清理临时缓存", isPresented: $showingClearAlert) {
                Button("取消", role: .cancel) {}
                Button("清空", role: .destructive) {
                    Task {
                        await OnlineImageLoader.shared.clearAllCache()
                        PageUpscalerPipeline.shared.clearCache()
                        ImageFilterPipeline.shared.clearCache()
                        await refreshCacheSize()
                    }
                }
            } message: {
                Text("将清空在线浏览产生的临时图片缓存与近期 2x 高清超分位图，不会删除已离线下载的漫画章节。")
            }
    }

    private func refreshCacheSize() async {
        let bytes = await OnlineImageLoader.shared.diskCacheSizeBytes()
        cacheSizeText = OfflineDownloadManager.formatBytes(bytes)
        let offlineBytes = await OnlineImageLoader.shared.offlineDiskSizeBytes()
        offlineSizeText = OfflineDownloadManager.formatBytes(offlineBytes)
    }
}
