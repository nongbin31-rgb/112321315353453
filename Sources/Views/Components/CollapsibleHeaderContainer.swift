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

    /// 顶栏实时测得高度（用于判断滚动位置是否已回到顶部占位区，并同步修正下拉刷新圆圈纵坐标）
    public var headerHeight: CGFloat = 150 {
        didSet {
            #if canImport(UIKit)
            if let sv = observedScrollView {
                applyRefreshControlOffsetIfNeeded(to: sv)
            }
            #endif
        }
    }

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

        if !pendingCollapsed {
            // 向下浏览超过顶部 48pt 且连续上推累积超过 22pt -> 收起整块顶栏
            if y > 48 && accumulatedDelta > 22 {
                accumulatedDelta = 0
                pendingCollapsed = true
                setCollapsedOnMain(true)
            }
        } else {
            // 向上回滑中途保持隐藏；仅当已回滑进入最顶部顶栏占位区时才提前衔接展开，避免露出顶部空白
            let topRevealLimit = max(36, min(headerHeight * 0.55, 96))
            if y <= topRevealLimit && accumulatedDelta < -16 {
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

// MARK: - 顶部渐进式高斯模糊钟罩（复刻高原区满模糊 + Smoothstep 无缝羽化曲线，全版本 iOS 15 ~ iOS 26 通用）

/// 在隐藏系统导航栏、列表内容向上滚入状态栏区域时，提供无硬切边的渐进式高斯模糊：
/// - 状态栏安全区（高原区）：满额双层高斯模糊，确保时间、灵动岛与电量清晰可读
/// - 状态栏下方羽化区：按 Smoothstep S 曲线 (1 - x^2(3 - 2x)) 10 阶平滑衰减至 0，零接缝溶入清晰画面
/// - 极轻自适应氛围薄纱：避免实心色块割裂，保留底层漫画封面的柔润色调透出
public struct ProgressiveTopEdgeBlurView: View {
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme

    /// 状态栏安全区下方额外向下羽化的高度（pt）
    public var featherHeight: CGFloat
    /// 是否显示（跟随外层动画平滑淡入淡出）
    public var isVisible: Bool

    public init(featherHeight: CGFloat = 38, isVisible: Bool = true) {
        self.featherHeight = featherHeight
        self.isVisible = isVisible
    }

    public var body: some View {
        let palette = AppTheme.palette(for: visualTheme)
        let isDark = (colorScheme == .dark)

        Color.clear
            .frame(height: featherHeight)
            .frame(maxWidth: .infinity)
            .background(
                GeometryReader { geo in
                    let totalHeight = max(1, geo.size.height)
                    let statusHeight = max(0, totalHeight - featherHeight)
                    let plateauRatio = min(0.76, max(0.32, statusHeight / totalHeight))

                    ZStack {
                        // 纯净通透单层超薄高斯模糊（去掉发白的 Material.regular，透出底层封面缤纷色泽，10 阶 Smoothstep 无缝羽化）
                        Rectangle()
                            .fill(Material.ultraThin)
                            .mask(
                                LinearGradient(
                                    stops: Self.smoothstepMaskStops(plateau: plateauRatio, end: 1.0),
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                        // 极轻氛围压边（浅色 6% / 深色 14%，对齐 Wenku8 5.5% 通透度，不再发白发闷）
                        LinearGradient(
                            stops: Self.shadeStops(
                                baseColor: isDark ? Color.black : palette.pageStart,
                                peakAlpha: isDark ? 0.16 : 0.08,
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
            // Smoothstep: 起点与终点斜率均为 0，彻底消除人眼可见的模糊边界线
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
            .init(color: baseColor.opacity(peakAlpha * 0.92), location: p),
            .init(color: baseColor.opacity(peakAlpha * 0.42), location: p + (1.0 - p) * 0.45),
            .init(color: baseColor.opacity(0.0), location: 1.0),
        ]
    }
}

// MARK: - 通用悬浮可收起顶栏包裹层

/// 将顶部多行区块（标题 + 搜索框 + 筛选条）作为悬浮平面叠放在滚动内容上方：
/// - 在列表顶端时背景透明，自然透出纸墨网格底纹
/// - 向下浏览收起时整块平滑上移隐藏，顶部平滑浮现高原 + Smoothstep 渐进式高斯模糊钟罩（iOS 15 ~ iOS 26 全版本一致生效）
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
            // 下滑收起顶栏后：全版本（iOS 15 ~ iOS 26）呈现顶部高原 + Smoothstep 渐进式高斯模糊钟罩
            ProgressiveTopEdgeBlurView(
                featherHeight: 38,
                isVisible: collapsed
            )

            // 完整顶栏主体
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
