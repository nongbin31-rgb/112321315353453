import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 滚动收起顶栏状态控制器

/// 监听宿主纵向 UIScrollView（兼容 ScrollView / UITableView / UICollectionView）：
/// - 手指上推向下浏览超过阈值时平滑收起整个顶部区块
/// - 向上回滑浏览中途保持隐藏不打扰，仅在滑回列表顶部区域时平滑展开
/// - 自动过滤顶部与底部橡皮筋回弹（Bounce），杜绝到底松手误弹与临界抖动
public final class CollapsibleHeaderController: ObservableObject {
    @Published public private(set) var isCollapsed: Bool = false
    @Published public private(set) var isScrolledPastTop: Bool = false

    /// 顶栏完整展开态总高度（用于判断滚动位置是否已回到顶部占位区，并同步修正下拉刷新圆圈纵坐标）
    public var headerHeight: CGFloat = 150 {
        didSet {
            #if canImport(UIKit)
            if let sv = observedScrollView {
                applyRefreshControlOffsetIfNeeded(to: sv)
            }
            #endif
        }
    }

    /// 两段式吸顶顶栏中「常驻主标题行」的高度（仅在启用两段式顶栏时由容器测量更新）
    public var pinnedHeaderHeight: CGFloat = 0

    /// 在非沉浸橱窗页面（书架 / 发现常规视图 / 足迹）上禁用 iOS 26 系统官方 topEdgeEffect，完全交由自研物理渐进高斯模糊接管
    public var disableSystemTopEdgeEffect: Bool = false

    /// 可选自定义刷新圆圈垂直下移偏移量（用于如沉浸橱窗等忽略顶部安全区的页面；为 nil 时默认跟随 headerHeight）
    public var customRefreshControlOffset: CGFloat? = nil {
        didSet {
            #if canImport(UIKit)
            if let sv = observedScrollView {
                applyRefreshControlOffsetIfNeeded(to: sv)
            }
            #endif
        }
    }

    /// 在 iOS 26 上是否在顶部静止区（y <= 24）临时隐藏原生顶部边缘模糊（供全屏出血巨幕海报顶部保持清澈，下滑超过 24pt 后自动开启柔和钟罩）
    public var hideTopEdgeEffectAtRest: Bool = false

    /// 是否禁用下拉刷新圆圈偏移（原生导航栏页面由系统自动定位，无需干预）
    public var disableRefreshControlOffset: Bool = false

    /// 外部强制锁定展开（如正在输入搜索词、书架多选编辑模式、空列表等）
    public var forceExpanded: Bool = false {
        didSet {
            if forceExpanded {
                pendingCollapsed = false
                if isCollapsed {
                    setCollapsedOnMain(false, animated: true)
                }
            }
        }
    }

    private var pendingCollapsed: Bool = false
    private var pendingPastTop: Bool = false
    private var lastOffsetY: CGFloat = 0
    private var hasInitialSample: Bool = false
    private var accumulatedDelta: CGFloat = 0
    private var lastToggleTimestamp: CFTimeInterval = 0

    #if canImport(UIKit)
    private weak var observedScrollView: UIScrollView?
    private var offsetObservation: NSKeyValueObservation?
    #endif

    public init() {}

    deinit {
        #if canImport(UIKit)
        offsetObservation?.invalidate()
        #endif
    }

    public func expandImmediately(animated: Bool = true) {
        accumulatedDelta = 0
        pendingCollapsed = false
        setCollapsedOnMain(false, animated: animated)
    }

    public func resetForContentReload() {
        accumulatedDelta = 0
        hasInitialSample = false
        pendingCollapsed = false
        pendingPastTop = false
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.isScrolledPastTop {
                self.isScrolledPastTop = false
            }
            if self.isCollapsed {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                    self.isCollapsed = false
                }
            }
        }
    }

    private func setCollapsedOnMain(_ target: Bool, animated: Bool = true) {
        lastToggleTimestamp = CACurrentMediaTime()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCollapsed != target else { return }
            if animated {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.88)) {
                    self.isCollapsed = target
                }
            } else {
                self.isCollapsed = target
            }
        }
    }

    private func setPastTopOnMain(_ target: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isScrolledPastTop != target else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                self.isScrolledPastTop = target
            }
        }
    }

    #if canImport(UIKit)
    private var resolvedRefreshControlOffset: CGFloat {
        if let custom = customRefreshControlOffset {
            return max(0, custom)
        }
        return max(0, headerHeight)
    }

    private func applyRefreshControlOffsetIfNeeded(to scrollView: UIScrollView) {
        guard !disableRefreshControlOffset else { return }
        let offset = resolvedRefreshControlOffset
        guard offset > 0.5, let refreshControl = scrollView.refreshControl else {
            return
        }
        if refreshControl.clipsToBounds {
            refreshControl.clipsToBounds = false
        }
        let targetOriginY = -offset
        if abs(refreshControl.bounds.origin.y - targetOriginY) > 0.5 {
            refreshControl.bounds = CGRect(
                x: refreshControl.bounds.origin.x,
                y: targetOriginY,
                width: refreshControl.bounds.size.width,
                height: refreshControl.bounds.size.height
            )
        }
    }

    private func syncTopEdgeEffect(for scrollView: UIScrollView, y: CGFloat) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), AppDesignStyle.usesLiquidGlass {
            if disableSystemTopEdgeEffect {
                if !scrollView.topEdgeEffect.isHidden {
                    scrollView.topEdgeEffect.isHidden = true
                }
                return
            }
            let shouldHide = hideTopEdgeEffectAtRest && y <= 24
            if scrollView.topEdgeEffect.isHidden != shouldHide {
                scrollView.topEdgeEffect.isHidden = shouldHide
            }
            if !shouldHide {
                scrollView.topEdgeEffect.style = .soft
            }
        }
        #endif
    }

    public func attachIfNeeded(to scrollView: UIScrollView) {
        let currentY = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        syncTopEdgeEffect(for: scrollView, y: currentY)
        scrollView.scrollsToTop = true
        applyRefreshControlOffsetIfNeeded(to: scrollView)

        guard observedScrollView !== scrollView else { return }
        offsetObservation?.invalidate()
        observedScrollView = scrollView
        hasInitialSample = false
        accumulatedDelta = 0

        offsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
            self?.handleScroll(sv)
        }
    }

    private func handleScroll(_ scrollView: UIScrollView) {
        let topInset = scrollView.adjustedContentInset.top
        let y = scrollView.contentOffset.y + topInset

        syncTopEdgeEffect(for: scrollView, y: y)

        // 处于顶部或下拉刷新负偏移区时，实时保持系统刷新圆圈位于悬浮顶栏正下方的空白处
        if y <= 24 {
            applyRefreshControlOffsetIfNeeded(to: scrollView)
        }

        let pastTop = y > 6
        if pendingPastTop != pastTop {
            pendingPastTop = pastTop
            setPastTopOnMain(pastTop)
        }

        if forceExpanded {
            lastOffsetY = y
            hasInitialSample = true
            accumulatedDelta = 0
            if pendingCollapsed {
                pendingCollapsed = false
                setCollapsedOnMain(false)
            }
            return
        }

        // 1. 滑回列表顶部（含下拉刷新负偏移区、点击系统状态栏自动回顶）：无条件展开顶栏
        if y <= 24 {
            lastOffsetY = max(0, y)
            hasInitialSample = true
            accumulatedDelta = 0
            if pendingCollapsed {
                pendingCollapsed = false
                setCollapsedOnMain(false)
            }
            return
        }

        guard hasInitialSample else {
            lastOffsetY = y
            hasInitialSample = true
            return
        }

        let dy = y - lastOffsetY
        lastOffsetY = y

        guard abs(dy) > 0.2 else { return }

        // 2. 内容总高度不足以顺畅滚动时不收起，防止短列表回弹闪烁
        let scrollableSlack = (scrollView.contentSize.height + scrollView.adjustedContentInset.bottom) - scrollView.bounds.height
        if scrollableSlack < 72 {
            if pendingCollapsed {
                pendingCollapsed = false
                setCollapsedOnMain(false)
            }
            return
        }

        // 3. 过滤底部越界橡皮筋回弹（滑到底松手回退会产生 dy < 0，不应误触发状态跳变）
        let maxOffset = max(0, scrollableSlack)
        if y >= maxOffset - 10 && !scrollView.isDragging {
            return
        }

        // 4. 仅在手指真实拖拽或惯性滑动时累积同向位移
        guard scrollView.isDragging || scrollView.isDecelerating else { return }

        if (dy > 0 && accumulatedDelta < 0) || (dy < 0 && accumulatedDelta > 0) {
            accumulatedDelta = 0
        }
        accumulatedDelta += dy

        let now = CACurrentMediaTime()
        guard now - lastToggleTimestamp >= 0.16 else { return }

        let trayHeight = pinnedHeaderHeight > 1 ? max(0, headerHeight - pinnedHeaderHeight) : headerHeight
        if !pendingCollapsed {
            // 向下浏览超过次级区中段且连续上推累积超过阈值 -> 仅收起搜索框与筛选区，保留主标题行
            let collapseStartY = pinnedHeaderHeight > 1 ? max(38, min(trayHeight * 0.58, 86)) : 48.0
            if y > collapseStartY && accumulatedDelta > 18 {
                accumulatedDelta = 0
                pendingCollapsed = true
                setCollapsedOnMain(true)
            }
        } else {
            // 向上回滑中途保持精简吸顶态不打扰；接近顶部占位临界区前提前平滑展开，确保零空白断层
            let topRevealLimit: CGFloat
            if pinnedHeaderHeight > 1 {
                topRevealLimit = max(36, trayHeight + 12)
            } else {
                topRevealLimit = max(36, min(headerHeight * 0.55, 96))
            }
            if y <= topRevealLimit && accumulatedDelta < -12 {
                accumulatedDelta = 0
                pendingCollapsed = false
                setCollapsedOnMain(false)
            }
        }
    }
    #endif
}

// MARK: - UIKit 纵向滚动宿主探针（同时兼容 ScrollView 与 List）

#if canImport(UIKit)
public struct ScrollViewAncestorProbe: UIViewRepresentable {
    @ObservedObject public var controller: CollapsibleHeaderController
    /// 是否同时扫描父级同层子视图（用于挂在 List 外层背景时定位 UITableView / UICollectionView）
    public var searchSiblings: Bool

    public init(controller: CollapsibleHeaderController, searchSiblings: Bool = false) {
        self.controller = controller
        self.searchSiblings = searchSiblings
    }

    public func makeUIView(context: Context) -> ProbeUIView {
        let view = ProbeUIView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onResolve = { [weak controller] sv in
            controller?.attachIfNeeded(to: sv)
        }
        view.searchSiblings = searchSiblings
        return view
    }

    public func updateUIView(_ uiView: ProbeUIView, context: Context) {
        uiView.searchSiblings = searchSiblings
        uiView.onResolve = { [weak controller] sv in
            controller?.attachIfNeeded(to: sv)
        }
        uiView.resolveScrollViewIfNeeded()
    }

    public final class ProbeUIView: UIView {
        var searchSiblings: Bool = false
        var onResolve: ((UIScrollView) -> Void)?

        public override func didMoveToWindow() {
            super.didMoveToWindow()
            resolveScrollViewIfNeeded()
        }

        public override func layoutSubviews() {
            super.layoutSubviews()
            resolveScrollViewIfNeeded()
        }

        func resolveScrollViewIfNeeded() {
            guard window != nil else { return }
            // 1. 优先沿父视图链向上查找纵向滚动宿主（ScrollView / List 行内探针）
            var cursor = superview
            while let current = cursor {
                if let sv = current as? UIScrollView, Self.isPrimaryVerticalScrollView(sv) {
                    onResolve?(sv)
                    return
                }
                cursor = current.superview
            }

            // 2. 可选：在近邻父容器的子视图树中查找纵向 UITableView / UICollectionView（List 外层兜底）
            if searchSiblings {
                var host = superview
                for _ in 0..<3 {
                    guard let container = host else { break }
                    if let found = Self.findVerticalScrollView(in: container, depth: 0) {
                        onResolve?(found)
                        return
                    }
                    host = container.superview
                }
            }
        }

        private static func isPrimaryVerticalScrollView(_ sv: UIScrollView) -> Bool {
            if sv.alwaysBounceHorizontal && !sv.alwaysBounceVertical {
                return false
            }
            return sv.bounds.height > 120
        }

        private static func findVerticalScrollView(in root: UIView, depth: Int) -> UIScrollView? {
            guard depth <= 5 else { return nil }
            for sub in root.subviews {
                if let sv = sub as? UIScrollView, isPrimaryVerticalScrollView(sv) {
                    return sv
                }
                if let nested = findVerticalScrollView(in: sub, depth: depth + 1) {
                    return nested
                }
            }
            return nil
        }
    }
}
#endif

// MARK: - 顶栏动态高度测量

private struct CollapsibleHeaderHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

private struct PinnedMastheadHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

private struct CollapsibleTrayHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

public extension View {
    /// 测量顶栏实时渲染高度，供下方滚动容器顶部等高占位使用
    func measureCollapsibleHeaderHeight(_ onChange: @escaping (CGFloat) -> Void) -> some View {
        self.background(
            GeometryReader { geo in
                Color.clear
                    .preference(key: CollapsibleHeaderHeightKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(CollapsibleHeaderHeightKey.self) { newHeight in
            guard newHeight > 1 else { return }
            onChange(newHeight)
        }
    }

    /// 测量两段式顶栏中常驻主标题行高度
    fileprivate func measurePinnedMastheadHeight(_ onChange: @escaping (CGFloat) -> Void) -> some View {
        self.background(
            GeometryReader { geo in
                Color.clear
                    .preference(key: PinnedMastheadHeightKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(PinnedMastheadHeightKey.self) { newHeight in
            guard newHeight > 1 else { return }
            onChange(newHeight)
        }
    }

    /// 测量两段式顶栏中可收起次级区自然高度
    fileprivate func measureCollapsibleTrayHeight(_ onChange: @escaping (CGFloat) -> Void) -> some View {
        self.background(
            GeometryReader { geo in
                Color.clear
                    .preference(key: CollapsibleTrayHeightKey.self, value: geo.size.height)
            }
        )
        .onPreferenceChange(CollapsibleTrayHeightKey.self) { newHeight in
            guard newHeight >= 0 else { return }
            onChange(newHeight)
        }
    }

    /// 跨版本隐藏 List 行分割线（iOS 15+）
    @ViewBuilder
    func compatListRowSeparatorHidden() -> some View {
        if #available(iOS 15.0, *) {
            self.listRowSeparator(.hidden)
        } else {
            self
        }
    }
}

// MARK: - 物理级三阶渐进高斯模糊引擎（全版本 iOS 15 ~ iOS 26 通用，零依赖 iOS 26 官方模糊）

#if canImport(UIKit)
private struct ProgressiveBlurBackdropRepresentable: UIViewRepresentable {
    let isDark: Bool
    let featherHeight: CGFloat
    let coveredContentHeight: CGFloat
    let plateauContentRatio: CGFloat

    func makeUIView(context: Context) -> ProgressiveBlurContainerUIView {
        let view = ProgressiveBlurContainerUIView()
        view.configure(
            isDark: isDark,
            featherHeight: featherHeight,
            coveredContentHeight: coveredContentHeight,
            plateauContentRatio: plateauContentRatio
        )
        return view
    }

    func updateUIView(_ uiView: ProgressiveBlurContainerUIView, context: Context) {
        uiView.configure(
            isDark: isDark,
            featherHeight: featherHeight,
            coveredContentHeight: coveredContentHeight,
            plateauContentRatio: plateauContentRatio
        )
    }

    static func dismantleUIView(_ uiView: ProgressiveBlurContainerUIView, coordinator: ()) {
        uiView.teardownAnimators()
    }
}

private final class ProgressiveBlurContainerUIView: UIView {
    private struct BlurLayerSpec {
        let fraction: CGFloat
        let startRatioOffset: CGFloat
        let endRatioOffset: CGFloat
    }

    // 三阶物理模糊半径递减：顶峰饱满模糊 -> 中腰柔焦过渡 -> 尾迹无痕消散，杜绝单层 Alpha 叠化产生的重影
    private static let specs: [BlurLayerSpec] = [
        BlurLayerSpec(fraction: 0.94, startRatioOffset: -0.10, endRatioOffset: 0.42),
        BlurLayerSpec(fraction: 0.58, startRatioOffset: 0.02, endRatioOffset: 0.74),
        BlurLayerSpec(fraction: 0.26, startRatioOffset: 0.14, endRatioOffset: 1.00),
    ]

    private var effectViews: [UIVisualEffectView] = []
    private var maskLayers: [CAGradientLayer] = []
    private var animators: [UIViewPropertyAnimator] = []
    private var activeObserver: NSObjectProtocol?

    private var currentIsDark: Bool?
    private var featherHeight: CGFloat = 38
    private var coveredContentHeight: CGFloat = 0
    private var plateauContentRatio: CGFloat = 0.45

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true

        for _ in Self.specs {
            let effectView = UIVisualEffectView(effect: nil)
            effectView.isUserInteractionEnabled = false
            effectView.backgroundColor = .clear
            let maskLayer = CAGradientLayer()
            maskLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
            maskLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
            effectView.layer.mask = maskLayer
            addSubview(effectView)
            effectViews.append(effectView)
            maskLayers.append(maskLayer)
        }

        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, let isDark = self.currentIsDark else { return }
            self.rebuildAnimators(isDark: isDark)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        isDark: Bool,
        featherHeight: CGFloat,
        coveredContentHeight: CGFloat,
        plateauContentRatio: CGFloat
    ) {
        let styleChanged = (currentIsDark != isDark)
        let geometryChanged = abs(self.featherHeight - featherHeight) > 0.5
            || abs(self.coveredContentHeight - coveredContentHeight) > 0.5
            || abs(self.plateauContentRatio - plateauContentRatio) > 0.01

        self.featherHeight = featherHeight
        self.coveredContentHeight = coveredContentHeight
        self.plateauContentRatio = min(max(plateauContentRatio, 0.0), 1.0)

        if styleChanged || animators.isEmpty {
            currentIsDark = isDark
            rebuildAnimators(isDark: isDark)
        }
        if styleChanged || geometryChanged {
            setNeedsLayout()
        }
    }

    private func rebuildAnimators(isDark: Bool) {
        for anim in animators {
            anim.stopAnimation(true)
        }
        animators.removeAll()
        let style: UIBlurEffect.Style = isDark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight
        for (idx, effectView) in effectViews.enumerated() {
            effectView.effect = nil
            let anim = UIViewPropertyAnimator(duration: 1.0, curve: .linear) {
                effectView.effect = UIBlurEffect(style: style)
            }
            anim.pausesOnCompletion = true
            anim.fractionComplete = Self.specs[idx].fraction
            animators.append(anim)
        }
    }

    func teardownAnimators() {
        for anim in animators {
            anim.stopAnimation(true)
        }
        animators.removeAll()
        if let observer = activeObserver {
            NotificationCenter.default.removeObserver(observer)
            activeObserver = nil
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        if let isDark = currentIsDark {
            rebuildAnimators(isDark: isDark)
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        guard bounds.width > 0, h > 1 else { return }

        let safeTop = max(0, h - featherHeight - coveredContentHeight)
        let coreEnd = safeTop + coveredContentHeight * plateauContentRatio
        let basePlateau = min(0.92, max(0.28, coreEnd / h))
        let tailSpan = max(0.06, 1.0 - basePlateau)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for idx in effectViews.indices {
            effectViews[idx].frame = bounds
            maskLayers[idx].frame = bounds

            let spec = Self.specs[idx]
            let startLoc = min(0.92, max(0.12, basePlateau + tailSpan * spec.startRatioOffset))
            let endLoc = min(1.0, max(startLoc + 0.06, basePlateau + tailSpan * spec.endRatioOffset))
            let (colors, locations) = Self.smoothstepStops(start: startLoc, end: endLoc)
            maskLayers[idx].colors = colors
            maskLayers[idx].locations = locations
        }
        CATransaction.commit()
    }

    private static func smoothstepStops(start: CGFloat, end: CGFloat) -> ([CGColor], [NSNumber]) {
        var colors: [CGColor] = [
            UIColor.black.cgColor,
            UIColor.black.cgColor,
        ]
        var locs: [NSNumber] = [
            0.0,
            NSNumber(value: Double(start)),
        ]
        let steps = 7
        for i in 1...steps {
            let u = CGFloat(i) / CGFloat(steps)
            let alpha = max(0.0, 1.0 - (u * u * (3.0 - 2.0 * u)))
            let loc = start + (end - start) * u
            colors.append(UIColor.black.withAlphaComponent(alpha).cgColor)
            locs.append(NSNumber(value: Double(loc)))
        }
        if end < 1.0 {
            colors.append(UIColor.clear.cgColor)
            locs.append(1.0)
        }
        return (colors, locs)
    }
}
#endif

/// 在隐藏系统导航栏、列表内容向上滚入状态栏与主标题区域时，提供无硬切边的物理渐进式高斯模糊：
/// - 弃用 iOS 26 系统官方 topEdgeEffect，跨 iOS 15 ~ iOS 26 保持 100% 一致的视觉柔焦
/// - 3 阶物理模糊半径递减 + Smoothstep S 曲线羽化，底层漫画封面如光晕般柔滑散开
public struct ProgressiveTopEdgeBlurView: View {
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme

    /// 主覆盖区底缘下方额外向下羽化的高度（pt）
    public var featherHeight: CGFloat
    /// 额外覆盖的常驻主标题高度（pt，0 表示仅覆盖安全区 + featherHeight）
    public var coveredContentHeight: CGFloat
    /// 高原满模糊区覆盖 `coveredContentHeight` 的比例（0.45 适合图 2 渐进标题钟罩；1.0 适合整块面板全覆盖）
    public var plateauContentRatio: CGFloat
    /// 是否显示（跟随外层动画平滑淡入淡出）
    public var isVisible: Bool

    public init(
        featherHeight: CGFloat = 38,
        coveredContentHeight: CGFloat = 0,
        plateauContentRatio: CGFloat = 0.45,
        isVisible: Bool = true
    ) {
        self.featherHeight = featherHeight
        self.coveredContentHeight = coveredContentHeight
        self.plateauContentRatio = plateauContentRatio
        self.isVisible = isVisible
    }

    public var body: some View {
        let palette = AppTheme.palette(for: visualTheme)
        let isDark = (colorScheme == .dark)
        let bodyHeight = max(1, coveredContentHeight + featherHeight)

        Color.clear
            .frame(height: bodyHeight)
            .frame(maxWidth: .infinity)
            .background(
                GeometryReader { geo in
                    let totalHeight = max(1, geo.size.height)
                    let safeTop = max(0, totalHeight - bodyHeight)
                    let plateauRatio = min(0.92, max(0.28, (safeTop + coveredContentHeight * plateauContentRatio) / totalHeight))

                    ZStack {
                        #if canImport(UIKit)
                        ProgressiveBlurBackdropRepresentable(
                            isDark: isDark,
                            featherHeight: featherHeight,
                            coveredContentHeight: coveredContentHeight,
                            plateauContentRatio: plateauContentRatio
                        )
                        #else
                        Rectangle()
                            .fill(Material.ultraThin)
                            .mask(
                                LinearGradient(
                                    stops: Self.smoothstepMaskStops(plateau: plateauRatio, end: 1.0),
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        #endif

                        // 极轻呼吸氛围薄纱：浅色模式微提亮托住黑色标题与状态栏，深色模式柔和压暗，同时绝不遮死底层绚丽色晕
                        LinearGradient(
                            stops: Self.shadeStops(
                                baseColor: isDark ? Color.black : (palette.isArchive ? palette.pageStart : Color.white),
                                peakAlpha: isDark ? 0.30 : 0.20,
                                plateau: plateauRatio
                            ),
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .ignoresSafeArea(edges: .top)
            )
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(false)
    }

    private static func smoothstepMaskStops(plateau: CGFloat, end: CGFloat) -> [Gradient.Stop] {
        let clampedPlateau = min(max(plateau, 0.0), 0.96)
        let clampedEnd = min(max(end, clampedPlateau + 0.02), 1.0)
        var stops: [Gradient.Stop] = [
            .init(color: Color.black, location: 0.0),
            .init(color: Color.black, location: clampedPlateau),
        ]
        let steps = 8
        for i in 1...steps {
            let u = CGFloat(i) / CGFloat(steps)
            let alpha = max(0.0, 1.0 - (u * u * (3.0 - 2.0 * u)))
            let loc = clampedPlateau + (clampedEnd - clampedPlateau) * u
            stops.append(.init(color: Color.black.opacity(alpha), location: loc))
        }
        if clampedEnd < 1.0 {
            stops.append(.init(color: Color.clear, location: 1.0))
        }
        return stops
    }

    private static func shadeStops(baseColor: Color, peakAlpha: Double, plateau: CGFloat) -> [Gradient.Stop] {
        let p = min(max(plateau, 0.0), 0.92)
        return [
            .init(color: baseColor.opacity(peakAlpha), location: 0.0),
            .init(color: baseColor.opacity(peakAlpha * 0.85), location: p * 0.88),
            .init(color: baseColor.opacity(peakAlpha * 0.36), location: p + (1.0 - p) * 0.42),
            .init(color: baseColor.opacity(0.0), location: 1.0),
        ]
    }
}

// MARK: - 图 2 风格两段式悬浮吸顶顶栏（保留大标题行，独立收起搜索框与筛选区）

/// 将顶部区块拆分为「常驻主标题行」与「可收起次级工具区」：
/// - 顶部静止态：背景完全透明，完整展示主标题 + 搜索框 + 来源/分类/分组条
/// - 展开微滚态：整块顶栏背后呈柔和高斯模糊衬底，搜索与筛选正常可用
/// - 吸顶收起态：仅保留大标题行与右侧悬浮按钮，隐藏搜索框与次级条，背后无缝切换为图 2 物理渐进高斯模糊钟罩
public struct CollapsibleTwoStageTopBarOverlay<Masthead: View, Tray: View>: View {
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject public var controller: CollapsibleHeaderController
    @Binding public var expandedHeight: CGFloat
    @Binding public var pinnedHeight: CGFloat
    @ViewBuilder public let masthead: () -> Masthead
    @ViewBuilder public let tray: () -> Tray

    @State private var measuredMastheadHeight: CGFloat = 52
    @State private var measuredTrayHeight: CGFloat = 0

    public init(
        controller: CollapsibleHeaderController,
        expandedHeight: Binding<CGFloat>,
        pinnedHeight: Binding<CGFloat>,
        @ViewBuilder masthead: @escaping () -> Masthead,
        @ViewBuilder tray: @escaping () -> Tray
    ) {
        self.controller = controller
        self._expandedHeight = expandedHeight
        self._pinnedHeight = pinnedHeight
        self.masthead = masthead
        self.tray = tray
    }

    public var body: some View {
        let palette = AppTheme.palette(for: visualTheme)
        let isDark = (colorScheme == .dark)
        let collapsed = controller.isCollapsed && !controller.forceExpanded
        let showExpandedPlate = controller.isScrolledPastTop && !collapsed
        let showCollapsedProgressiveBlur = collapsed

        ZStack(alignment: .top) {
            // 1. 吸顶收起态（图 2 核心效果）：覆盖安全区 + 主标题行 + 底部 28pt Smoothstep 物理渐进高斯模糊
            ProgressiveTopEdgeBlurView(
                featherHeight: 28,
                coveredContentHeight: measuredMastheadHeight,
                isVisible: showCollapsedProgressiveBlur
            )

            // 2. 主标题行 + 可折叠次级工具区
            VStack(spacing: 0) {
                masthead()
                    .measurePinnedMastheadHeight { h in
                        if abs(measuredMastheadHeight - h) > 0.5 {
                            measuredMastheadHeight = h
                        }
                        if abs(pinnedHeight - h) > 0.5 {
                            pinnedHeight = h
                        }
                        syncExpandedHeight()
                    }
                    .zIndex(2)

                tray()
                    .fixedSize(horizontal: false, vertical: true)
                    .measureCollapsibleTrayHeight { h in
                        guard !collapsed else { return }
                        if abs(measuredTrayHeight - h) > 0.5 {
                            measuredTrayHeight = h
                        }
                        syncExpandedHeight()
                    }
                    .frame(
                        height: collapsed ? 0 : (measuredTrayHeight > 0 ? measuredTrayHeight : nil),
                        alignment: .top
                    )
                    .offset(y: collapsed ? -min(max(measuredTrayHeight, 40) * 0.35, 36) : 0)
                    .opacity(collapsed ? 0 : 1)
                    .clipped()
                    .allowsHitTesting(!collapsed)
                    .zIndex(1)
            }
            .background(alignment: .top) {
                // 展开态微滚衬底：同样采用全版本物理高斯模糊（禁用 iOS 26 官方模糊），柔和托住搜索框与筛选区
                ZStack(alignment: .bottom) {
                    ZStack {
                        #if canImport(UIKit)
                        ProgressiveBlurBackdropRepresentable(
                            isDark: isDark,
                            featherHeight: 12,
                            coveredContentHeight: max(1, expandedHeight),
                            plateauContentRatio: 1.0
                        )
                        #else
                        Rectangle()
                            .fill(Material.ultraThin)
                        #endif

                        (isDark ? Color.black : (palette.isArchive ? palette.pageStart : Color.white))
                            .opacity(isDark ? 0.36 : 0.42)
                    }
                    .ignoresSafeArea(edges: .top)

                    Rectangle()
                        .fill(palette.hairline.opacity(0.55))
                        .frame(height: 0.5)
                }
                .opacity(showExpandedPlate ? 1 : 0)
                .allowsHitTesting(false)
            }
        }
        .onAppear {
            syncExpandedHeight()
        }
    }

    private func syncExpandedHeight() {
        let total = max(measuredMastheadHeight, measuredMastheadHeight + measuredTrayHeight)
        controller.pinnedHeaderHeight = measuredMastheadHeight
        controller.headerHeight = total
        if abs(pinnedHeight - measuredMastheadHeight) > 0.5 {
            pinnedHeight = measuredMastheadHeight
        }
        if abs(expandedHeight - total) > 0.5 {
            expandedHeight = total
        }
    }
}

// MARK: - 通用悬浮可收起顶栏包裹层（向后兼容保留）

/// 将顶部多行区块作为悬浮平面叠放在滚动内容上方（向后兼容旧调用）
public struct CollapsibleTopBarOverlay<Header: View>: View {
    @Environment(\.appVisualTheme) private var visualTheme
    @ObservedObject public var controller: CollapsibleHeaderController
    @Binding public var measuredHeight: CGFloat
    @ViewBuilder public let header: () -> Header

    public init(
        controller: CollapsibleHeaderController,
        measuredHeight: Binding<CGFloat>,
        @ViewBuilder header: @escaping () -> Header
    ) {
        self.controller = controller
        self._measuredHeight = measuredHeight
        self.header = header
    }

    public var body: some View {
        let palette = AppTheme.palette(for: visualTheme)
        let collapsed = controller.isCollapsed && !controller.forceExpanded
        let showFloatingPlate = controller.isScrolledPastTop && !collapsed

        ZStack(alignment: .top) {
            ProgressiveTopEdgeBlurView(
                featherHeight: 38,
                isVisible: collapsed
            )

            header()
                .measureCollapsibleHeaderHeight { h in
                    controller.headerHeight = h
                    if abs(measuredHeight - h) > 0.5 {
                        measuredHeight = h
                    }
                }
                .background(
                    ZStack(alignment: .bottom) {
                        ZStack {
                            Rectangle()
                                .fill(palette.isArchive ? Material.ultraThin : Material.regular)
                            if palette.isArchive {
                                palette.pageStart.opacity(AppDesignStyle.usesLiquidGlass ? 0.68 : 0.88)
                            }
                        }
                        .opacity(showFloatingPlate ? 0.96 : 0)
                        .ignoresSafeArea(edges: .top)

                        if showFloatingPlate {
                            Rectangle()
                                .fill(palette.hairline)
                                .frame(height: 0.7)
                        }
                    }
                )
                .offset(y: collapsed ? -(measuredHeight + 72) : 0)
                .opacity(collapsed ? 0 : 1)
                .allowsHitTesting(!collapsed)
        }
        .onAppear {
            if measuredHeight > 1 {
                controller.headerHeight = measuredHeight
            }
        }
    }
}
