import SwiftUI
import UIKit

/// 画质增强配置与实时对比交互视图（ReaderImageUpscalerConfigView）
public struct ReaderImageUpscalerConfigView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var flagshipModelStore = FlagshipUpscalerModelStore.shared
    @ObservedObject private var pcStore = RemotePCUpscalerStore.shared

    /// 用于实时预览的原始参考图像
    public let imageForPreview: UIImage
    /// 当前页面缓存键（与阅读器主流水线共享缓存，避免预览重复计算）
    public let pageKey: String?

    // MARK: - 内部状态（完全对齐原版字段）

    @State private var isEnhancing: Bool = false
    @State private var enhanceProgressText: String = ""
    @State private var previewTask: Task<Void, Never>? = nil
    @State private var previewGeneration: UInt64 = 0
    @State private var isConfigPanelHided: Bool = false
    @State private var isCompareMode: Bool = true
    @State private var compareToastMessage: String? = nil
    @State private var compareToastTask: Task<Void, Never>? = nil
    @State private var upscaledImage: UIImage? = nil
    @State private var upscaleError: String? = nil
    @State private var performanceResult: String? = nil
    private enum PreviewDragMode {
        case divider
        case pan
    }

    @State private var revealPercent: CGFloat = 0.5 // 0.0 ~ 1.0 分屏对比滑块位置
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var activeDragMode: PreviewDragMode? = nil
    @State private var dragStartDividerX: CGFloat = 0
    @State private var isPinching: Bool = false
    @State private var showingAnime4KFAQ: Bool = false
    @State private var showingUpscalerFAQ: Bool = false
    @State private var showingFlagshipStore: Bool = false
    @State private var showingRemotePCConfig: Bool = false

    /// 真实有效的预览图像（具备自动兜底回退样张机制）
    private var activeImage: UIImage {
        if imageForPreview.size.width > 0 {
            return imageForPreview
        }
        if let sample = ReaderTextureCache.shared.previewSampleImage() {
            return sample
        }
        for ext in ["jpg", "png", "heic"] {
            if let path = Bundle.main.path(forResource: "Starry_night_in_manga_original", ofType: ext),
               let img = UIImage(contentsOfFile: path) {
                return img
            }
            if let path = Bundle.main.path(forResource: "Texture_Preview_sample", ofType: ext),
               let img = UIImage(contentsOfFile: path) {
                return img
            }
        }
        return imageForPreview
    }

    public init(imageForPreview: UIImage, pageKey: String? = nil) {
        self.imageForPreview = imageForPreview
        self.pageKey = pageKey
    }

    private func clampedPreviewOffset(
        _ proposed: CGSize,
        scale: CGFloat,
        containerSize: CGSize
    ) -> CGSize {
        guard scale > 1.001, containerSize.width > 0, containerSize.height > 0, activeImage.size.width > 0 else {
            return .zero
        }
        let fitted = ZoomableImageView.Coordinator.calculateImageAspectFitRect(
            imageSize: activeImage.size,
            bounds: CGRect(origin: .zero, size: containerSize)
        ).size
        let maxX = max(0, (fitted.width * scale - containerSize.width) / 2)
        let maxY = max(0, (fitted.height * scale - containerSize.height) / 2)
        return CGSize(
            width: min(max(proposed.width, -maxX), maxX),
            height: min(max(proposed.height, -maxY), maxY)
        )
    }

    public var body: some View {
        CompatNavigationContainer {
            ZStack {
                Color.black.ignoresSafeArea()

                // 1. 核心画面区：支持对比开关（开启时与阅读器 SplitCompareView 完全同步，关闭时完整预览超分成品）
                GeometryReader { geo in
                    let width = max(geo.size.width, 1)
                    let height = max(geo.size.height, 1)
                    let dividerX = max(24, min(width - 24, width * revealPercent))
                    let effectiveOffset = clampedPreviewOffset(panOffset, scale: zoomScale, containerSize: geo.size)
                    let isDraggingDivider = (activeDragMode == .divider)
                    let showingSplitCompare = isCompareMode && upscaledImage != nil

                    ZStack {
                        if let upscaled = upscaledImage, isCompareMode {
                            // 右侧底层：超分后图像（与阅读器 SplitCompareView 层序完全一致）
                            Image(uiImage: upscaled)
                                .resizable()
                                .scaledToFit()
                                .scaleEffect(zoomScale)
                                .offset(effectiveOffset)
                                .frame(width: width, height: height)
                                .clipped()

                            // 左侧裁剪层：原始图像
                            if activeImage.size.width > 0 {
                                Image(uiImage: activeImage)
                                    .resizable()
                                    .scaledToFit()
                                    .scaleEffect(zoomScale)
                                    .offset(effectiveOffset)
                                    .frame(width: width, height: height)
                                    .clipped()
                                    .mask(
                                        HStack(spacing: 0) {
                                            Rectangle().frame(width: dividerX)
                                            Spacer(minLength: 0)
                                        }
                                    )
                            }

                            // 共享分屏分割线与磨砂拖拽手柄
                            SplitCompareDividerOverlay(
                                dividerX: dividerX,
                                containerHeight: height,
                                isDragging: isDraggingDivider
                            )
                        } else {
                            // 关闭对比（或尚未超分完成）：保留同一缩放平移坐标完整呈现画面
                            let displayImg = upscaledImage ?? activeImage
                            if displayImg.size.width > 0 {
                                Image(uiImage: displayImg)
                                    .resizable()
                                    .scaledToFit()
                                    .scaleEffect(zoomScale)
                                    .offset(effectiveOffset)
                                    .frame(width: width, height: height)
                                    .clipped()
                            } else {
                                VStack(spacing: 12) {
                                    ProgressView().tint(.white)
                                    Text("正在准备页面图像...")
                                        .font(.subheadline)
                                        .foregroundStyle(.white.opacity(0.8))
                                }
                            }
                        }

                        // 正在推理中的 HUD 遮罩
                        if isEnhancing {
                            ZStack {
                                Color.black.opacity(0.4)
                                VStack(spacing: 12) {
                                    ProgressView()
                                        .progressViewStyle(CircularProgressViewStyle(tint: .white))
                                        .scaleEffect(1.4)
                                    Text(enhanceProgressText.isEmpty ? "AI 超分渲染中..." : "AI 超分渲染中... \(enhanceProgressText)")
                                        .font(.subheadline)
                                        .foregroundColor(.white)
                                }
                                .padding(24)
                                .background(.ultraThinMaterial)
                                .cornerRadius(14)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            if zoomScale > 1.05 {
                                zoomScale = 1.0
                                lastZoomScale = 1.0
                                panOffset = .zero
                                lastPanOffset = .zero
                            } else {
                                zoomScale = 2.5
                                lastZoomScale = 2.5
                                panOffset = .zero
                                lastPanOffset = .zero
                            }
                        }
                    }
                    .onTapGesture(count: 1) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            isConfigPanelHided.toggle()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { val in
                                guard !isPinching else { return }
                                if activeDragMode == nil {
                                    let startX = val.startLocation.x
                                    let startY = val.startLocation.y
                                    let handleDistance = hypot(startX - dividerX, startY - height / 2)
                                    let hitDivider = showingSplitCompare && (abs(startX - dividerX) <= 30 || handleDistance <= 40)

                                    if zoomScale > 1.01 && !hitDivider {
                                        activeDragMode = .pan
                                        lastPanOffset = effectiveOffset
                                    } else if showingSplitCompare {
                                        activeDragMode = .divider
                                        dragStartDividerX = dividerX
                                        if hitDivider {
                                            UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.55)
                                        }
                                    }
                                }

                                switch activeDragMode {
                                case .divider:
                                    let newX = dragStartDividerX + val.translation.width
                                    revealPercent = max(0.05, min(0.95, newX / width))
                                case .pan:
                                    let proposed = CGSize(
                                        width: lastPanOffset.width + val.translation.width,
                                        height: lastPanOffset.height + val.translation.height
                                    )
                                    panOffset = clampedPreviewOffset(proposed, scale: zoomScale, containerSize: geo.size)
                                case .none:
                                    break
                                }
                            }
                            .onEnded { _ in
                                if activeDragMode == .pan {
                                    let settled = clampedPreviewOffset(panOffset, scale: zoomScale, containerSize: geo.size)
                                    panOffset = settled
                                    lastPanOffset = settled
                                }
                                activeDragMode = nil
                            }
                    )
                    .simultaneousGesture(
                        MagnificationGesture()
                            .onChanged { val in
                                if !isPinching {
                                    isPinching = true
                                    activeDragMode = nil
                                    lastPanOffset = effectiveOffset
                                }
                                let newScale = max(1.0, min(4.0, lastZoomScale * val))
                                let ratio = newScale / max(lastZoomScale, 1.0)
                                let scaledOffset = CGSize(
                                    width: lastPanOffset.width * ratio,
                                    height: lastPanOffset.height * ratio
                                )
                                zoomScale = newScale
                                panOffset = clampedPreviewOffset(scaledOffset, scale: newScale, containerSize: geo.size)
                            }
                            .onEnded { _ in
                                isPinching = false
                                if zoomScale <= 1.02 {
                                    withAnimation(.spring(response: 0.25, dampingFraction: 0.88)) {
                                        zoomScale = 1.0
                                        panOffset = .zero
                                    }
                                    lastZoomScale = 1.0
                                    lastPanOffset = .zero
                                } else {
                                    lastZoomScale = zoomScale
                                    let settled = clampedPreviewOffset(panOffset, scale: zoomScale, containerSize: geo.size)
                                    panOffset = settled
                                    lastPanOffset = settled
                                }
                            }
                    )
                }

                // 2. 顶部/底部悬浮提示、对比角标与配置面板
                VStack(spacing: 0) {
                    // 操作反馈提示或性能耗时 / 报错浮层（有错误或未出对比图时即使隐藏控制面板也保留显示）
                    if let toast = compareToastMessage {
                        HStack(spacing: 6) {
                            Image(systemName: "rectangle.split.2x1")
                                .foregroundColor(.white.opacity(0.95))
                            Text(toast)
                                .font(.caption.weight(.medium))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.82), in: Capsule())
                        .padding(.top, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    } else if let perf = performanceResult, (!isConfigPanelHided || upscaleError != nil) {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: upscaleError == nil ? "timer" : "exclamationmark.triangle.fill")
                                .foregroundColor(upscaleError == nil ? .white.opacity(0.9) : .orange)
                            Text(perf)
                                .font(.caption)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                        }
                        .foregroundColor(.white.opacity(0.95))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(upscaleError == nil ? Color.black.opacity(0.75) : Color.red.opacity(0.78))
                        .cornerRadius(16)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    Spacer()

                    // 与阅读器完全一致的左右对比角标（原图 1x vs 引擎 Nx）
                    if isCompareMode && upscaledImage != nil {
                        SplitCompareBadgesRow(
                            engineLabel: store.upscalerConfig.model.displayName,
                            scaleFactor: store.upscalerConfig.outputScaleFactor
                        )
                        .padding(.horizontal, 16)
                        .padding(.bottom, isConfigPanelHided ? 24 : 10)
                        .transition(.opacity)
                    }

                    // 底部控制面板（对齐原版 ReaderImageUpscalerConfigView）
                    if !isConfigPanelHided {
                        configSheetPanel
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
            .navigationTitle("画质增强 - 配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showingUpscalerFAQ = true
                    } label: {
                        Image(systemName: "questionmark.circle")
                            .foregroundColor(.white)
                    }
                }

                ToolbarItem(placement: .principal) {
                    Text("画质增强 - 配置")
                        .font(.headline)
                        .foregroundColor(.white)
                }
            }
            .compatSplitTrailingToolbar(
                first: {
                    let isCompareActive = isCompareMode && upscaledImage != nil
                    Button {
                        togglePreviewCompareMode()
                    } label: {
                        Image(systemName: "rectangle.split.2x1")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isCompareActive ? Color.accentColor : Color.white)
                    }
                    .accessibilityLabel(isCompareActive ? "退出原图对比" : "原图对比")
                },
                second: {
                    Button("完成") {
                        dismiss()
                    }
                    .foregroundColor(.white)
                }
            )
            .compatToolbarBackgroundDark()
            .sheet(isPresented: $showingUpscalerFAQ) {
                upscalerFAQSheet
            }
            .sheet(isPresented: $showingAnime4KFAQ) {
                anime4kFAQSheet
            }
            .sheet(isPresented: $showingFlagshipStore) {
                CompatNavigationContainer {
                    FlagshipUpscalerStoreView(isPresentedModally: true)
                        .environmentObject(store)
                        .environment(\.appVisualTheme, store.appVisualTheme)
                }
            }
            .sheet(isPresented: $showingRemotePCConfig) {
                CompatNavigationContainer {
                    RemotePCUpscalerConfigView(isPresentedModally: true)
                        .environmentObject(store)
                        .environment(\.appVisualTheme, store.appVisualTheme)
                }
            }
            .task {
                // 首次进入时自动运行一次预览
                triggerPreviewEnhance()
            }
            .onChange(of: store.upscalerConfig.reloadKey) { _ in
                // 切换超分引擎、输出放大倍率、预设或尺寸限制时自动重算对比图
                triggerPreviewEnhance()
            }
            .onDisappear {
                previewTask?.cancel()
                previewTask = nil
                compareToastTask?.cancel()
                compareToastTask = nil
            }
        }
    }

    // MARK: - 底部控制卡片

    private var configSheetPanel: some View {
        VStack(spacing: 14) {
            // 全局开启开关
            Toggle("启用 AI 画质增强（会有额外功耗）", isOn: $store.enableImageUpscaler)
                .font(.headline)
                .foregroundColor(.white)
                .tint(.blue)

            Text(
                store.upscalerConfig.bypassSizeLimit
                    ? "已放宽至硬件安全上限（最高 \(ImageUpscalerConfig.hardMaxOutputPixelCount / 1_000_000)M 输出像素），仍保留实时可用内存与后台 GPU 保护防重启。"
                    : "已按设备内存自适应输出上限（\(ImageUpscalerConfig.maxOutputPixelCountThreshold / 1_000_000)M 像素）与 Metal 瓦片分块保护，兼顾高画质与低显存稳定运行。"
            )
                .font(.caption2)
                .foregroundColor(.white.opacity(0.6))
                .frame(maxWidth: .infinity, alignment: .leading)

            Divider().background(Color.white.opacity(0.2))

            // 引擎切换：Anime4K / Anime4K AI / Waifu2x / 旗舰 AI / PC 显卡
            UpscalerEngineSelectorBar(selection: $store.upscalerConfig.model, darkOverlayStyle: true)

            // 各引擎专属参数
            switch store.upscalerConfig.model {
            case .anime4k:
                anime4kSettingsSection
            case .anime4kCoreML:
                anime4kCoreMLSettingsSection
            case .waifu2x:
                waifu2xSettingsSection
            case .flagshipCoreML:
                flagshipCoreMLSettingsSection
            case .remotePC:
                remotePCSettingsSection
            }

            // 高清原图智能跳过
            HStack {
                Text("高清原图跳过")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.9))
                Spacer()
                Picker("高清原图跳过", selection: $store.upscalerConfig.smartSkipMinWidth) {
                    ForEach(UpscalerSmartSkipThreshold.allCases) { threshold in
                        Text(threshold.displayName).tag(threshold.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .tint(.white)
            }

            // 增强后平滑淡入
            Toggle("增强后平滑淡入", isOn: $store.transitionAfterImageUpscaled)
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.9))
                .tint(.blue)

            // 解除总像素尺寸限制开关
            Toggle("解除超分尺寸限制（慎用）", isOn: $store.upscalerConfig.bypassSizeLimit)
                .font(.subheadline)
                .foregroundColor(.white.opacity(0.9))
                .tint(.orange)

            // 重新预览效果按钮（点击时自动取消上一次未完成的推理，立刻按新参数重算）
            Button {
                triggerPreviewEnhance()
            } label: {
                HStack {
                    Image(systemName: "sparkles")
                    Text(isEnhancing ? "重新预览" : "预览效果")
                        .font(.body.weight(.semibold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 42)
                .background(Color.blue)
                .cornerRadius(10)
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(.ultraThinMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .stroke(Color.white.opacity(0.15), lineWidth: 1)
                )
        )
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 16)
        .padding(.bottom, 20)
    }

    // MARK: - Anime4K 配置项

    private var anime4kSettingsSection: some View {
        VStack(spacing: 10) {
            HStack {
                Text("预设模式")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.9))
                Spacer()
                Button {
                    showingAnime4KFAQ = true
                } label: {
                    HStack(spacing: 4) {
                        Text("模式区别")
                            .font(.caption)
                        Image(systemName: "info.circle")
                            .font(.caption)
                    }
                    .foregroundColor(.blue)
                }
            }

            Picker("Anime4K 预设", selection: $store.upscalerConfig.anime4k.preset) {
                ForEach(Anime4kPreset.allCases) { p in
                    Text(p.displayName).tag(p)
                }
            }
            .pickerStyle(.menu)
            .tint(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.1))
            .cornerRadius(8)

            HStack {
                Toggle("细化线条", isOn: $store.upscalerConfig.anime4k.thinLines)
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.9))
                    .tint(.blue)
                Spacer(minLength: 20)
                Toggle("线条加黑", isOn: $store.upscalerConfig.anime4k.darkenLines)
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.9))
                    .tint(.blue)
            }
        }
    }

    // MARK: - Anime4K CoreML 配置项

    private var anime4kCoreMLSettingsSection: some View {
        VStack(spacing: 8) {
            HStack {
                Text("神经网络模型")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.9))
                Spacer()
                Text("输出 \(store.upscalerConfig.anime4kCoreML.scaleFactor)x · ANE")
                    .font(.caption)
                    .foregroundColor(.cyan)
            }

            Picker("Anime4K AI 模型", selection: $store.upscalerConfig.anime4kCoreML) {
                ForEach(Anime4kCoreMLModel.allCases) { m in
                    Text(m.displayName).tag(m)
                }
            }
            .pickerStyle(.menu)
            .tint(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.1))
            .cornerRadius(8)
        }
    }

    // MARK: - Waifu2x 配置项

    private var waifu2xSettingsSection: some View {
        VStack(spacing: 8) {
            HStack {
                Text("预设模型")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.9))
                Spacer()
            }

            Picker("Waifu2x 模型", selection: $store.upscalerConfig.waifu2x) {
                ForEach(Waifu2xModel.allCases) { m in
                    Text(m.displayName).tag(m)
                }
            }
            .pickerStyle(.menu)
            .tint(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.1))
            .cornerRadius(8)
        }
    }

    // MARK: - 旗舰 AI（按需下载 CoreML）配置项

    private var flagshipCoreMLSettingsSection: some View {
        let installedList = flagshipModelStore.installedOrderedList
        let activeDesc = flagshipModelStore.descriptor(for: store.upscalerConfig.flagshipModelID)
        let activeInstalled = flagshipModelStore.isInstalled(store.upscalerConfig.flagshipModelID)

        return VStack(spacing: 8) {
            HStack {
                Text("旗舰模型")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.9))
                Spacer()
                if let activeDesc, activeInstalled {
                    Text("\(activeDesc.architecture) · \(activeDesc.scale)x · ANE")
                        .font(.caption)
                        .foregroundColor(.cyan)
                } else {
                    Text("按需下载 · 0 预占体积")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            }

            if !installedList.isEmpty {
                Picker("旗舰 AI 模型", selection: $store.upscalerConfig.flagshipModelID) {
                    ForEach(installedList) { rec in
                        Text("\(rec.descriptor.name) (\(rec.descriptor.scale)x)")
                            .tag(rec.descriptor.id)
                    }
                }
                .pickerStyle(.menu)
                .tint(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.1))
                .cornerRadius(8)
                .onAppear {
                    if !activeInstalled, let first = installedList.first {
                        store.upscalerConfig.flagshipModelID = first.descriptor.id
                    }
                }
            }

            Button {
                showingFlagshipStore = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: installedList.isEmpty ? "icloud.and.arrow.down" : "cpu")
                        .font(.caption.weight(.semibold))
                    Text(installedList.isEmpty ? "前往旗舰模型商店下载（SPAN / Real-CUGAN / PLKSR）" : "管理 / 下载更多旗舰模型（已装 \(installedList.count) 个）")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.6))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 远程 PC 显卡算力配置项

    private var remotePCSettingsSection: some View {
        let modelList = pcStore.models

        return VStack(spacing: 8) {
            HStack {
                Text("电脑显卡推理")
                    .font(.subheadline)
                    .foregroundColor(.white.opacity(0.9))
                Spacer()
                if let h = pcStore.healthStatus {
                    Text("\(h.gpu) · \(store.upscalerConfig.outputScaleFactor)x")
                        .font(.caption)
                        .foregroundColor(.green)
                        .lineLimit(1)
                } else {
                    Text(pcStore.endpoint.summaryAddress)
                        .font(.caption)
                        .foregroundColor(pcStore.endpoint.isConfigured ? .cyan : .orange)
                        .lineLimit(1)
                }
            }

            if !modelList.isEmpty {
                Picker("PC 模型", selection: $store.upscalerConfig.remotePC.modelID) {
                    Text("自动选择首个模型").tag("")
                    ForEach(modelList) { item in
                        Text("\(item.name) (\(item.scale)x)")
                            .tag(item.id)
                    }
                }
                .pickerStyle(.menu)
                .tint(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.white.opacity(0.1))
                .cornerRadius(8)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("输出放大倍率")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white.opacity(0.88))
                    Spacer()
                    Text(store.upscalerConfig.remotePC.outputScaleMode.displayName)
                        .font(.caption.weight(.bold))
                        .foregroundColor(.cyan)
                }

                HStack(spacing: 5) {
                    ForEach(RemotePCOutputScaleMode.allCases) { mode in
                        let selected = store.upscalerConfig.remotePC.outputScaleMode == mode
                        Button {
                            store.upscalerConfig.remotePC.outputScaleMode = mode
                        } label: {
                            Text(mode.shortName)
                                .font(.caption2.weight(selected ? .bold : .medium))
                                .foregroundColor(selected ? .white : .white.opacity(0.78))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(selected ? Color.blue : Color.white.opacity(0.12))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Text(store.upscalerConfig.remotePC.outputScaleMode.subtitle)
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.62))

                if store.upscalerConfig.remotePC.outputScaleMode == .native,
                   RemotePCUpscalerRegistrySnapshot.scaleFactor(for: store.upscalerConfig.remotePC.modelID) >= 4 {
                    HStack(spacing: 8) {
                        Text("4x 原生像素极大且耗时较长，条漫推荐改用 2x 提速 3~4 倍")
                            .font(.caption2)
                            .foregroundColor(.orange)
                        Spacer()
                        Button("切 2x 画质") {
                            store.upscalerConfig.remotePC.outputScaleMode = .scale2xQuality
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.blue, in: Capsule())
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(10)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("回传图像编码")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white.opacity(0.88))
                    Spacer()
                    Text(store.upscalerConfig.remotePC.outputFormat.displayName)
                        .font(.caption2.weight(.medium))
                        .foregroundColor(.cyan)
                }

                HStack(spacing: 6) {
                    ForEach(RemotePCOutputFormat.allCases) { fmt in
                        let selected = store.upscalerConfig.remotePC.outputFormat == fmt
                        Button {
                            store.upscalerConfig.remotePC.outputFormat = fmt
                        } label: {
                            Text(fmt.shortName)
                                .font(.caption2.weight(selected ? .bold : .medium))
                                .foregroundColor(selected ? .white : .white.opacity(0.78))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(selected ? Color.blue : Color.white.opacity(0.12))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(10)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("后台预超分页数")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.white.opacity(0.88))
                    Spacer()
                    Text("向后 \(store.upscalerConfig.remotePC.preloadAheadCount) 页")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundColor(.green)
                }

                HStack(spacing: 5) {
                    ForEach(1...8, id: \.self) { count in
                        let selected = store.upscalerConfig.remotePC.preloadAheadCount == count
                        Button {
                            store.upscalerConfig.remotePC.preloadAheadCount = count
                        } label: {
                            Text("\(count)")
                                .font(.caption2.weight(selected ? .bold : .medium).monospacedDigit())
                                .foregroundColor(selected ? .white : .white.opacity(0.78))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(selected ? Color.green : Color.white.opacity(0.12))
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                if store.readerPreloadMode.isEnabled && store.enableUpscalerPreload {
                    Text("电脑空闲时顺序接力提前超分并写入手机磁盘缓存，不耗手机算力；翻页时当前页自动插队优先。")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.62))
                } else {
                    HStack(spacing: 8) {
                        Text(
                            !store.readerPreloadMode.isEnabled
                                ? "当前“页面预载入策略”已关闭，后台预超分不会触发"
                                : "当前已关闭“空闲预热超分”开关，后台预超分不会触发"
                        )
                        .font(.caption2)
                        .foregroundColor(.orange)
                        Spacer()
                        Button("立即开启") {
                            if !store.readerPreloadMode.isEnabled {
                                store.readerPreloadMode = .standard
                            }
                            store.enableUpscalerPreload = true
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.orange, in: Capsule())
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(10)
            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            Button {
                showingRemotePCConfig = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "desktopcomputer")
                        .font(.caption.weight(.semibold))
                    Text(modelList.isEmpty ? "配置电脑 IP / 绑定 WebDAV 与拉取 chaiNNer 模型库" : "PC 显卡算力控制台（已发现 \(modelList.count) 个模型）")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundColor(.white.opacity(0.6))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 对比按钮交互 & 执行单次超分并更新状态

    private func togglePreviewCompareMode() {
        if isEnhancing {
            showCompareNotice("超分渲染中，完成后即可对比")
            return
        }
        if upscaledImage != nil {
            withAnimation(.easeInOut(duration: 0.2)) {
                isCompareMode.toggle()
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            showCompareNotice(isCompareMode ? "已开启分屏原图对比" : "已切换全屏超分成品预览")
            return
        }
        if let err = upscaleError {
            showCompareNotice(err)
            return
        }
        isCompareMode = true
        triggerPreviewEnhance()
    }

    private func showCompareNotice(_ text: String) {
        compareToastTask?.cancel()
        withAnimation(.easeInOut(duration: 0.18)) {
            compareToastMessage = text
        }
        compareToastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.2)) {
                compareToastMessage = nil
            }
            compareToastTask = nil
        }
    }

    private func triggerPreviewEnhance() {
        previewTask?.cancel()
        previewGeneration &+= 1
        let gen = previewGeneration
        previewTask = Task {
            await runPreviewEnhance(generation: gen)
        }
    }

    private func runPreviewEnhance(generation: UInt64) async {
        let target = activeImage
        guard target.size.width > 0, target.cgImage != nil || target.ciImage != nil else {
            await MainActor.run {
                guard self.previewGeneration == generation else { return }
                self.isEnhancing = false
                self.upscaledImage = nil
                self.upscaleError = "当前页面图片尚未加载完成，请稍候再试"
                self.performanceResult = "超分等待中: 正在加载原图"
            }
            return
        }

        let origDim = Self.pixelDimensions(of: target)
        let config = store.upscalerConfig
        let requestedScale = config.outputScaleFactor

        // 1. 与阅读器主流水线保持一致：高清原图跳过检测
        if config.smartSkipMinWidth > 0 && requestedScale > 1 && origDim.width >= config.smartSkipMinWidth {
            await MainActor.run {
                guard self.previewGeneration == generation else { return }
                self.isEnhancing = false
                self.enhanceProgressText = ""
                self.upscaledImage = nil
                self.upscaleError = "原图宽度 \(origDim.width)px 已达高清阈值（≥ \(config.smartSkipMinWidth)px），已跳过超分"
                self.performanceResult = self.upscaleError
            }
            return
        }

        // 2. 与阅读器主流水线保持一致：命中共享 L1 内存缓存直接 0ms 返回（确保与阅读器像素一致且零重复运算）
        let resolvedPageKey = pageKey ?? "preview://\(origDim.width)x\(origDim.height)"
        if let cached = PageUpscalerPipeline.shared.cachedImage(pageKey: resolvedPageKey, config: config) {
            let outDim = Self.pixelDimensions(of: cached)
            let ratioVal = Double(max(outDim.width, outDim.height)) / Double(max(1, max(origDim.width, origDim.height)))
            let ratioText = String(format: "%.2gx", ratioVal)
            await MainActor.run {
                guard self.previewGeneration == generation else { return }
                self.upscaledImage = cached
                self.isEnhancing = false
                self.enhanceProgressText = ""
                self.upscaleError = nil
                self.performanceResult = "\(origDim.width)×\(origDim.height) → \(outDim.width)×\(outDim.height) (\(ratioText)) · 命中阅读器缓存"
            }
            return
        }

        await MainActor.run {
            guard self.previewGeneration == generation else { return }
            self.isEnhancing = true
            self.enhanceProgressText = ""
            self.upscaleError = nil
        }

        let start = CFAbsoluteTimeGetCurrent()
        do {
            let workingOverhead = config.model == .remotePC ? 24 * 1024 * 1024 : 96 * 1024 * 1024
            _ = try UpscalerRuntimeGuard.shared.validateMemoryAndDimensions(
                width: origDim.width,
                height: origDim.height,
                scale: max(1, requestedScale),
                bypassSizeLimit: config.bypassSizeLimit,
                workingOverheadBytes: workingOverhead
            )

            let result: UIImage
            var remoteNotice: String? = nil
            switch config.model {
            case .anime4k:
                result = try await Anime4kService.shared.enhance(
                    image: target,
                    config: config.anime4k,
                    bypassSizeLimit: config.bypassSizeLimit,
                    progress: { pct in
                        DispatchQueue.main.async {
                            guard self.previewGeneration == generation else { return }
                            self.enhanceProgressText = pct
                        }
                    }
                )
            case .anime4kCoreML:
                result = try await Anime4kCoreMLService.shared.enhance(
                    image: target,
                    model: config.anime4kCoreML,
                    bypassSizeLimit: config.bypassSizeLimit,
                    progress: { pct in
                        DispatchQueue.main.async {
                            guard self.previewGeneration == generation else { return }
                            self.enhanceProgressText = pct
                        }
                    }
                )
            case .waifu2x:
                result = try await Waifu2xService.shared.enhance(
                    image: target,
                    model: config.waifu2x,
                    bypassSizeLimit: config.bypassSizeLimit,
                    progress: { pct in
                        DispatchQueue.main.async {
                            guard self.previewGeneration == generation else { return }
                            self.enhanceProgressText = pct
                        }
                    }
                )
            case .flagshipCoreML:
                result = try await UniversalCoreMLUpscalerService.shared.enhance(
                    image: target,
                    modelID: config.flagshipModelID,
                    bypassSizeLimit: config.bypassSizeLimit,
                    progress: { pct in
                        DispatchQueue.main.async {
                            guard self.previewGeneration == generation else { return }
                            self.enhanceProgressText = pct
                        }
                    }
                )
            case .remotePC:
                let remoteOut = try await RemotePCUpscalerService.shared.enhance(
                    image: target,
                    pageKey: resolvedPageKey,
                    config: config,
                    priority: 0,
                    progress: { pct in
                        DispatchQueue.main.async {
                            guard self.previewGeneration == generation else { return }
                            self.enhanceProgressText = pct
                        }
                    }
                )
                result = remoteOut.image
                remoteNotice = remoteOut.notice
            }

            guard !Task.isCancelled else { return }
            let elapsed = CFAbsoluteTimeGetCurrent() - start
            let outDim = Self.pixelDimensions(of: result)
            let ratioVal = Double(max(outDim.width, outDim.height)) / Double(max(1, max(origDim.width, origDim.height)))
            let ratioText = String(format: "%.2gx", ratioVal)
            let secStr = String(format: "%.2f", elapsed)
            let extraNotice = remoteNotice.map { " · \($0)" } ?? ""

            await MainActor.run {
                guard self.previewGeneration == generation else { return }
                self.upscaledImage = result
                self.isEnhancing = false
                self.enhanceProgressText = ""
                self.performanceResult = "\(origDim.width)×\(origDim.height) → \(outDim.width)×\(outDim.height) (\(ratioText)) · \(secStr)s\(extraNotice)"
            }
        } catch is CancellationError {
            await MainActor.run {
                guard self.previewGeneration == generation else { return }
                self.isEnhancing = false
                self.enhanceProgressText = ""
            }
        } catch {
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.previewGeneration == generation else { return }
                self.upscaledImage = nil
                self.isEnhancing = false
                self.enhanceProgressText = ""
                self.upscaleError = error.localizedDescription
                self.performanceResult = "超分失败: \(error.localizedDescription)"
            }
        }
    }

    private static func pixelDimensions(of image: UIImage) -> (width: Int, height: Int) {
        if let cg = image.cgImage {
            switch image.imageOrientation {
            case .left, .leftMirrored, .right, .rightMirrored:
                return (cg.height, cg.width)
            default:
                return (cg.width, cg.height)
            }
        }
        return (
            max(1, Int((image.size.width * image.scale).rounded())),
            max(1, Int((image.size.height * image.scale).rounded()))
        )
    }

    // MARK: - FAQ 弹窗

    private var upscalerFAQSheet: some View {
        CompatNavigationContainer {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("关于 AI 画质增强")
                        .font(.title2.bold())
                    Text("本阅读器内置了端侧三轨超分辨率画质增强管线：")
                        .foregroundColor(.secondary)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Anime4K (Metal GPU 实时级)")
                            .font(.headline)
                        Text("基于 GPU 计算管线，毫秒级即时 2x 放大，针对二次元线条恢复与抗锯齿优化，功耗极低；超长条漫自动启用重叠分条无缝拼接，推荐日常连续翻页使用。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("2. Anime4K AI (CoreML / ANE 轻量化神经网)")
                            .font(.headline)
                        Text("将 Anime4K CNN 与 GAN 打包为 Apple CoreML 模型并由神经网络引擎批量推理，支持 1x 原尺寸去糊修复、2x/4x 一步到位预设及 GAN 3x/4x 强锐化，速度远快于 Waifu2x。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("3. Waifu2x (CoreML 深度卷积级)")
                            .font(.headline)
                        Text("依托 Apple Neural Engine (ANE) 批量执行 7 层深度卷积网络，提供印刷级 2x 无损放大与多档颗粒降噪，适合大画幅插画与精细画集阅览。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("4. 旗舰 AI (按需下载 SPAN / MangaJaNai / Real-CUGAN / RealPLKSR / Anime6B)")
                            .font(.headline)
                        Text("支持从「旗舰 AI 模型商店」按需下载预编译 FP16 CoreML 权重（也支持导入本地模型）：SPAN 专攻极速全彩去噪与细节保留；MangaJaNai 专精黑白日漫网点还原；Real-CUGAN 均衡保画风；RealPLKSR 与 Anime6B 专治重度模糊与低清老图。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("5. PC 显卡算力（RTX 显卡 / chaiNNer 协同超分）")
                            .font(.headline)
                        Text("在电脑端启动轻量超分服务后，手机可直接借助电脑显卡运行满血版 MangaJaNai、RealPLKSR、DAT2、HAT 等任意 PyTorch 模型，搭配同机 WebDAV 还可实现 0 上传硬盘直读，电脑离线时支持无缝降级为手机端模型。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("6. 智能输出像素保护与高清原图自动跳过")
                            .font(.headline)
                        Text("默认限制输出 ≤ 4800 万像素（等价 2x 时 12M 输入 / 4x 时 3M 输入）以防爆内存；同时可按原图宽度开启「高清原图跳过」，仅对低清模糊页执行超分，兼顾画质与续航。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                }
                .padding()
            }
            .navigationTitle("画质增强说明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("知道了") { showingUpscalerFAQ = false }
                }
            }
        }
    }

    private var anime4kFAQSheet: some View {
        CompatNavigationContainer {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Anime4K 各个模式的区别")
                        .font(.title2.bold())

                    Group {
                        Text("• Mode A + A (超分 + 超分)")
                            .font(.headline)
                        Text("适用于高质量原图，线条锐化与细节放大两遍，轮廓最清晰。")
                            .font(.subheadline).foregroundColor(.secondary)

                        Text("• Mode B + B (软线条 + 超分)")
                            .font(.headline)
                        Text("适用于线条柔和的水彩漫、灰度分镜，有效抑制边缘振铃光晕效应。")
                            .font(.subheadline).foregroundColor(.secondary)

                        Text("• Mode C + A (降噪 + 超分)")
                            .font(.headline)
                        Text("适用于早期扫描版或带有严重 JPEG 压缩块效应的泛黄老漫画。")
                            .font(.subheadline).foregroundColor(.secondary)

                        Text("• HQ 旗舰后缀")
                            .font(.headline)
                        Text("启用全尺寸 UL/UUL 深层算子，计算量更大，呈现极高精细度。")
                            .font(.subheadline).foregroundColor(.secondary)
                    }

                    Link(destination: ImageUpscalerConfig.anime4kTipURL) {
                        HStack {
                            Image(systemName: "safari")
                            Text("查看 bloc97/Anime4K 官方进阶指南")
                        }
                        .foregroundColor(.blue)
                        .padding(.top, 8)
                    }
                }
                .padding()
            }
            .navigationTitle("Anime4K 模式区别")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { showingAnime4KFAQ = false }
                }
            }
        }
    }
}
