import SwiftUI

/// 全局设置页（默认超分管线、翻页特效、缓存管理、开源许可说明）
public struct SettingsView: View {
    public var embeddedInNavigation: Bool = false

    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var downloadManager = OfflineDownloadManager.shared
    @ObservedObject private var localLibrary = LocalMangaLibraryManager.shared
    @ObservedObject private var wifiTransfer = WifiTransferManager.shared
    @ObservedObject private var webdavStore = WebDAVServerStore.shared
    @ObservedObject private var translationManager = MangaTranslationManager.shared
    @ObservedObject private var flagshipModelStore = FlagshipUpscalerModelStore.shared
    @ObservedObject private var pcStore = RemotePCUpscalerStore.shared

    @State private var cacheSizeText = "计算中..."
    @State private var offlineSizeText = "0.0 MB"
    @State private var showingClearAlert = false

    public init(embeddedInNavigation: Bool = false) {
        self.embeddedInNavigation = embeddedInNavigation
    }

    public var body: some View {
        if embeddedInNavigation {
            settingsFormContent
                .environment(\.appVisualTheme, store.appVisualTheme)
                .environment(\.appGlassBlur, store.appGlassBlur)
                .environment(\.appGlassOpacity, store.appGlassOpacity)
                .navigationBarTitleDisplayMode(.inline)
                .compatNavigationBarHidden(false)
        } else {
            CompatNavigationContainer {
                settingsFormContent
                    .environment(\.appVisualTheme, store.appVisualTheme)
                    .environment(\.appGlassBlur, store.appGlassBlur)
                    .environment(\.appGlassOpacity, store.appGlassOpacity)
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
                            .clipShape(
                                RoundedRectangle(
                                    cornerRadius: store.appVisualTheme.isArchive ? 6 : 14,
                                    style: .continuous
                                )
                            )
                            .overlay(
                                RoundedRectangle(
                                    cornerRadius: store.appVisualTheme.isArchive ? 6 : 14,
                                    style: .continuous
                                )
                                .strokeBorder(
                                    store.appVisualTheme.isArchive
                                        ? AppTheme.palette(for: .archive).hairline
                                        : Color.clear,
                                    lineWidth: 0.75
                                )
                            )
                            .shadow(
                                color: .black.opacity(store.appVisualTheme.isArchive ? 0.04 : 0.12),
                                radius: 6,
                                x: 0,
                                y: 3
                            )

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text("FirstLove")
                                    .font(.headline.weight(.bold))
                                ArchiveCodeLabel("ARCHIVE ED.")
                            }
                            Text("版本 1.0.0 · 双核 AI 超分引擎")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .themeListRowSurface(store.appVisualTheme)

                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("主题风格")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            ArchiveCodeLabel(store.appVisualTheme.codeLabel)
                        }

                        HStack(spacing: 10) {
                            ForEach(AppVisualTheme.allCases) { themeOption in
                                visualThemeOptionCard(themeOption)
                            }
                        }
                    }
                    .padding(.vertical, 4)

                    Picker("明暗模式", selection: $store.appColorScheme) {
                        ForEach(AppColorSchemePreference.allCases) { mode in
                            Text(mode.shortName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    glassAppearanceSettingsSection
                        .padding(.vertical, 4)
                } header: {
                    ArchiveSectionRuleHeader(title: "外观与主题", code: "00 / APPEARANCE")
                        .textCase(nil)
                } footer: {
                    Text("默认启用「纸墨档案」主题（暖米纸底、0.7pt 发丝细框与印前几何底纹），也可随时切换回 iOS 系统原生蓝白外观；模糊度与不透明度支持全应用顶部钟罩与悬浮按钮实时联动，阅读器内纸张背景仍可独立调节。")
                }
                .themeListRowSurface(store.appVisualTheme)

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

                    NavigationLink {
                        WebDAVServersView(embeddedInNavigation: true)
                    } label: {
                        HStack {
                            Label("WebDAV 服务器 (CHFS / NAS)", systemImage: "externaldrive.connected.to.line.below")
                            Spacer()
                            if webdavStore.servers.isEmpty {
                                Text("未连接")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("\(webdavStore.servers.count) 台已配置")
                                    .font(.footnote)
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                } header: {
                    ArchiveSectionRuleHeader(title: "在线图源与远程存储", code: "01 / SOURCES")
                        .textCase(nil)
                } footer: {
                    Text("管理在线漫画图源，或添加 Windows chfsgui / AList / NAS 等 WebDAV 服务器，免下载直接流式阅读散图目录与大体积 ZIP / CBZ。")
                }
                .themeListRowSurface(store.appVisualTheme)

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
                    ArchiveSectionRuleHeader(title: "生肉翻译", code: "02 / TRANSLATION")
                        .textCase(nil)
                } footer: {
                    Text("支持免费离线翻译（iOS 18+）、免 Key 在线翻译，以及 Gemini / 智谱 / DeepSeek 等 AI 大模型语境意译。")
                }
                .themeListRowSurface(store.appVisualTheme)

                Section {
                    Toggle("启用 AI 画质增强（会有额外功耗）", isOn: $store.enableImageUpscaler)

                    if store.enableImageUpscaler {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("超分引擎")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            UpscalerEngineSelectorBar(selection: $store.upscalerConfig.model)
                        }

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
                        case .flagshipCoreML:
                            if flagshipModelStore.installedOrderedList.isEmpty {
                                HStack(spacing: 8) {
                                    Image(systemName: "icloud.and.arrow.down")
                                        .foregroundStyle(.orange)
                                    Text("尚未下载任何旗舰模型，请点击下方进入模型商店一键获取")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Picker("旗舰 AI 模型", selection: $store.upscalerConfig.flagshipModelID) {
                                    ForEach(flagshipModelStore.installedOrderedList) { rec in
                                        Text("\(rec.descriptor.shortName) (\(rec.descriptor.scale)x)")
                                            .tag(rec.descriptor.id)
                                    }
                                }
                            }
                        case .remotePC:
                            if pcStore.models.isEmpty {
                                HStack(spacing: 8) {
                                    Image(systemName: "desktopcomputer")
                                        .foregroundStyle(.green)
                                    Text(pcStore.endpoint.isConfigured ? "请进入「PC 显卡算力控制台」连接电脑刷新模型库" : "请进入「PC 显卡算力控制台」绑定电脑或从 WebDAV 导入主机")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Picker("电脑端显卡模型", selection: $store.upscalerConfig.remotePC.modelID) {
                                    Text("自动选择首个模型").tag("")
                                    ForEach(pcStore.models) { item in
                                        Text("\(item.name) (\(item.scale)x)")
                                            .tag(item.id)
                                    }
                                }
                            }
                        }

                        NavigationLink(destination: FlagshipUpscalerStoreView()) {
                            HStack {
                                Label("旗舰 AI 模型商店", systemImage: "cpu")
                                Spacer()
                                Text(
                                    flagshipModelStore.installedOrderedList.isEmpty
                                        ? "SPAN / Real-CUGAN / PLKSR"
                                        : "已装 \(flagshipModelStore.installedOrderedList.count) 个 · \(flagshipModelStore.formattedTotalInstalledSize)"
                                )
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }

                        NavigationLink(destination: RemotePCUpscalerConfigView()) {
                            HStack {
                                Label("PC 显卡算力控制台", systemImage: "desktopcomputer")
                                Spacer()
                                Text(
                                    pcStore.healthStatus?.gpu
                                        ?? (pcStore.endpoint.isConfigured ? pcStore.endpoint.summaryAddress : "RTX 3060 / chaiNNer 协同")
                                )
                                    .font(.footnote)
                                    .foregroundStyle(pcStore.healthStatus != nil ? .green : .secondary)
                                    .lineLimit(1)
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
                    ArchiveSectionRuleHeader(title: "画质增强 - 全局配置", code: "03 / UPSCALER")
                        .textCase(nil)
                } footer: {
                    if store.upscalerConfig.bypassSizeLimit {
                        Text("已解除 4800 万输出像素限制，极端巨图或 4x 模式可能导致内存飙升或闪退；Anime4K 超长条漫已支持自动分条无缝拼接。")
                    } else {
                        Text("默认采用 4800 万输出像素智能保护（等价 2x 12M 输入 / 4x 3M 输入）；Anime4K 超长单边自动分条拼接，可按宽度自动跳过高清原图。")
                    }
                }
                .themeListRowSurface(store.appVisualTheme)

                Section {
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
                } header: {
                    ArchiveSectionRuleHeader(title: "浏览与视图排布", code: "04 / COLLECTION")
                        .textCase(nil)
                }
                .themeListRowSurface(store.appVisualTheme)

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
                                    .foregroundStyle(store.webtoonPageSpacing == 0 ? Color.secondary : AppTheme.palette(for: store.appVisualTheme).accent)
                                if store.webtoonPageSpacing > 0 {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            store.webtoonPageSpacing = 0
                                        }
                                        #if canImport(UIKit)
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        #endif
                                    } label: {
                                        let palette = AppTheme.palette(for: store.appVisualTheme)
                                        Text("归零")
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(palette.accentSoft, in: Capsule())
                                            .foregroundStyle(palette.accent)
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
                    ArchiveSectionRuleHeader(title: "阅读排版与翻页特效", code: "05 / READING")
                        .textCase(nil)
                } footer: {
                    if store.autoDetectMangaLayout {
                        Text("已开启智能排版：遇到韩漫/Webtoon 自动切换为长图无限滚动（条漫），遇到日漫自动切换为从右向左日漫翻页；亦可在阅读器中为每部漫画单独指定。")
                    } else {
                        Text("已关闭智能排版：所有漫画统一采用上方指定的默认排版方式。")
                    }
                }
                .themeListRowSurface(store.appVisualTheme)

                Section {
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
                } header: {
                    ArchiveSectionRuleHeader(title: "阅读背景与拟真纸质", code: "06 / PAPER")
                        .textCase(nil)
                }
                .themeListRowSurface(store.appVisualTheme)

                Section {
                    Picker("页面预载入策略", selection: $store.readerPreloadMode) {
                        ForEach(ReaderPreloadMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    if store.readerPreloadMode.isEnabled {
                        Toggle(
                            store.upscalerConfig.model == .remotePC ? "空闲预热 AI 超分（PC 接力）" : "空闲预热下一页 AI 超分",
                            isOn: $store.enableUpscalerPreload
                        )
                        if store.enableUpscalerPreload && store.upscalerConfig.model == .remotePC {
                            Stepper(
                                value: $store.upscalerConfig.remotePC.preloadAheadCount,
                                in: 1...8
                            ) {
                                HStack {
                                    Text("PC 预超分页数")
                                    Spacer()
                                    Text("向后 \(store.upscalerConfig.remotePC.preloadAheadCount) 页")
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        Toggle("章末自动预载下一话", isOn: $store.preloadNextChapter)
                    }
                } header: {
                    ArchiveSectionRuleHeader(title: "阅读预载入与性能", code: "07 / PRELOAD")
                        .textCase(nil)
                } footer: {
                    if store.readerPreloadMode.isEnabled {
                        Text("顺读方向自动预下载临近页面以消除翻页等待；启用 AI 画质增强时会在当前页渲染完成后静默预热后续页面（端侧引擎默认预热 1 页，PC 显卡模式支持向后 1~8 页顺序接力并落盘缓存）。")
                    } else {
                        Text("已关闭预载入：仅在翻到对应页时才发起下载与超分，最省流量与电量。")
                    }
                }
                .themeListRowSurface(store.appVisualTheme)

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
                                    .foregroundStyle(AppTheme.palette(for: store.appVisualTheme).accent)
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
                    ArchiveSectionRuleHeader(title: "存储与显存缓存", code: "08 / STORAGE")
                        .textCase(nil)
                } footer: {
                    Text("离线缓存漫画独立存储在永久目录中，清理临时浏览缓存不会影响已下载的离线章节。")
                }
                .themeListRowSurface(store.appVisualTheme)
            }
            .compatTopScrollEdgeSoftEffect()
            .compatScrollContentBackgroundHidden()
            .background(ArchivePageBackground())
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if !embeddedInNavigation {
                        Button("完成") {
                            dismiss()
                        }
                    }
                }
            }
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

    @ViewBuilder
    private var glassAppearanceSettingsSection: some View {
        let palette = AppTheme.palette(for: store.appVisualTheme)
        let isDefault = abs(store.appGlassBlur - AppStore.defaultGlassBlur) < 0.05
            && abs(store.appGlassOpacity - AppStore.defaultGlassOpacity) < 0.005

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("玻璃外观 · 实时预览")
                    .font(.subheadline.weight(.medium))
                Spacer()
                ArchiveCodeLabel("BLUR \(Int(store.appGlassBlur.rounded())) · \(Int((store.appGlassOpacity * 100).rounded()))%")
            }

            // 模拟顶栏穿越彩色封面的实时渐进模糊与悬浮按钮不透明度预览条
            glassLivePreviewCard(palette: palette)

            VStack(spacing: 4) {
                HStack {
                    Text("模糊度")
                        .font(.subheadline)
                    Spacer()
                    Text("\(Int(store.appGlassBlur.rounded()))")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.accent)
                }
                Slider(value: $store.appGlassBlur, in: 0...24, step: 1)
                    .tint(palette.accent)
            }

            VStack(spacing: 4) {
                HStack {
                    Text("不透明度")
                        .font(.subheadline)
                    if AppDesignStyle.usesLiquidGlass {
                        Text("（旧版 / 降级时生效）")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(Int((store.appGlassOpacity * 100).rounded()))%")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.accent)
                }
                Slider(value: $store.appGlassOpacity, in: 0...1, step: 0.01)
                    .tint(palette.accent)
            }

            HStack {
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        store.resetGlassAppearanceToDefaults()
                    }
                    #if canImport(UIKit)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    #endif
                } label: {
                    Text("恢复默认（模糊 8 · 87%）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(isDefault ? palette.muted : palette.accent)
                }
                .buttonStyle(.plain)
                .disabled(isDefault)
            }
        }
    }

    private func glassLivePreviewCard(palette: AppThemePalette) -> some View {
        let radius: CGFloat = palette.isArchive ? 4.5 : 10
        return ZStack(alignment: .top) {
            // 底层彩色封面与排版色带
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.93, green: 0.42, blue: 0.38), Color(red: 0.98, green: 0.72, blue: 0.34)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        VStack(alignment: .leading, spacing: 3) {
                            Spacer()
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.9)).frame(width: 34, height: 4)
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.65)).frame(width: 24, height: 3)
                        }
                        .padding(6),
                        alignment: .bottomLeading
                    )

                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.26, green: 0.54, blue: 0.95), Color(red: 0.54, green: 0.38, blue: 0.92)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        VStack(alignment: .leading, spacing: 3) {
                            Spacer()
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.9)).frame(width: 38, height: 4)
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.65)).frame(width: 22, height: 3)
                        }
                        .padding(6),
                        alignment: .bottomLeading
                    )

                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.16, green: 0.74, blue: 0.62), Color(red: 0.32, green: 0.80, blue: 0.44)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay(
                        VStack(alignment: .leading, spacing: 3) {
                            Spacer()
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.9)).frame(width: 30, height: 4)
                            RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.65)).frame(width: 20, height: 3)
                        }
                        .padding(6),
                        alignment: .bottomLeading
                    )
            }
            .padding(.horizontal, 10)
            .padding(.top, 14)
            .padding(.bottom, 8)
            .frame(height: 82)
            .background(palette.canvas)

            // 顶部实时纯高斯渐进钟罩
            ProgressiveTopEdgeBlurView(
                featherHeight: 34,
                coveredContentHeight: 20,
                plateauContentRatio: 0.55,
                blurRadiusOverride: store.appGlassBlur,
                ignoresTopSafeArea: false,
                isVisible: true
            )

            // 顶栏标题 + 随动悬浮按钮示范
            HStack(spacing: 6) {
                Text("书架")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(palette.ink)

                Spacer()

                CompatGlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .headerFloatingCircleStyle(size: 28, isFloating: true)

                        Image(systemName: "gearshape")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .headerFloatingCircleStyle(size: 28, isFloating: true)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
        }
        .frame(height: 82)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(palette.hairline, lineWidth: 0.75)
        )
    }

    @ViewBuilder
    private func visualThemeOptionCard(_ option: AppVisualTheme) -> some View {
        let isSelected = store.appVisualTheme == option
        let activePalette = AppTheme.palette(for: store.appVisualTheme)
        let radius: CGFloat = store.appVisualTheme.isArchive ? 4.5 : 10

        Button {
            guard store.appVisualTheme != option else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                store.appVisualTheme = option
            }
            #if canImport(UIKit)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            #endif
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                // 迷你主题材质色样条
                HStack(spacing: 4) {
                    if option.isArchive {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(red: 0.957, green: 0.953, blue: 0.937))
                            .frame(width: 18, height: 18)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2)
                                    .strokeBorder(Color(red: 0.847, green: 0.859, blue: 0.835), lineWidth: 0.8)
                            )
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(red: 0.992, green: 0.988, blue: 0.980))
                            .frame(width: 18, height: 18)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2)
                                    .strokeBorder(Color(red: 0.847, green: 0.859, blue: 0.835), lineWidth: 0.8)
                            )
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(red: 0.094, green: 0.094, blue: 0.094))
                            .frame(width: 18, height: 18)
                    } else {
                        Circle()
                            .fill(Color(uiColor: .systemGroupedBackground))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(Color.gray.opacity(0.25), lineWidth: 0.6))
                        Circle()
                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(Color.gray.opacity(0.25), lineWidth: 0.6))
                        Circle()
                            .fill(Color.blue)
                            .frame(width: 18, height: 18)
                    }

                    Spacer()

                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isSelected ? activePalette.accent : activePalette.muted.opacity(0.5))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(option.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(activePalette.ink)
                    Text(option.isArchive ? "暖米灰底 · 细框墨色" : "圆角投影 · 系统蓝色")
                        .font(.caption2)
                        .foregroundStyle(activePalette.muted)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(isSelected ? activePalette.accentSoft : activePalette.surfaceSubtle.opacity(0.55))
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        isSelected ? activePalette.accent : activePalette.hairline,
                        lineWidth: isSelected ? 1.2 : 0.75
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func refreshCacheSize() async {
        let bytes = await OnlineImageLoader.shared.diskCacheSizeBytes()
        cacheSizeText = OfflineDownloadManager.formatBytes(bytes)
        let offlineBytes = await OnlineImageLoader.shared.offlineDiskSizeBytes()
        offlineSizeText = OfflineDownloadManager.formatBytes(offlineBytes)
    }
}
