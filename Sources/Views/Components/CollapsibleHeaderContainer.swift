import SwiftUI
#if canImport(UIKit)
import ObjectiveC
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
    public var disableSystemTopEdgeEffect: Bool = false {
        didSet {
            #if canImport(UIKit)
            if let sv = observedScrollView {
                let y = sv.contentOffset.y + sv.adjustedContentInset.top
                syncEdgeEffects(for: sv, y: y)
            }
            #endif
        }
    }

    /// 禁用 iOS 26 系统官方 bottomEdgeEffect，交由 Wenku8 同款纯高斯 DockUnderlay 接管底部渐进模糊
    public var disableSystemBottomEdgeEffect: Bool = false {
        didSet {
            #if canImport(UIKit)
            if let sv = observedScrollView {
                let y = sv.contentOffset.y + sv.adjustedContentInset.top
                syncEdgeEffects(for: sv, y: y)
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

    private func syncEdgeEffects(for scrollView: UIScrollView, y: CGFloat) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), AppDesignStyle.usesLiquidGlass {
            if disableSystemTopEdgeEffect {
                if !scrollView.topEdgeEffect.isHidden {
                    scrollView.topEdgeEffect.isHidden = true
                }
            } else {
                let shouldHide = hideTopEdgeEffectAtRest && y <= 24
                if scrollView.topEdgeEffect.isHidden != shouldHide {
                    scrollView.topEdgeEffect.isHidden = shouldHide
                }
                if !shouldHide {
                    scrollView.topEdgeEffect.style = .soft
                }
            }

            if disableSystemBottomEdgeEffect {
                if !scrollView.bottomEdgeEffect.isHidden {
                    scrollView.bottomEdgeEffect.isHidden = true
                }
            }
        }
        #endif
    }

    public func attachIfNeeded(to scrollView: UIScrollView) {
        let currentY = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        syncEdgeEffects(for: scrollView, y: currentY)
        if !scrollView.scrollsToTop {
            scrollView.scrollsToTop = true
        }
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

        syncEdgeEffects(for: scrollView, y: y)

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
        private weak var lastResolvedScrollView: UIScrollView?
        private var isResolveScheduled = false

        public override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                lastResolvedScrollView = nil
            } else {
                scheduleResolveScrollViewIfNeeded(force: true)
            }
        }

        public override func layoutSubviews() {
            super.layoutSubviews()
            if let existing = lastResolvedScrollView, existing.window === window, existing.window != nil {
                return
            }
            scheduleResolveScrollViewIfNeeded(force: false)
        }

        func resolveScrollViewIfNeeded() {
            scheduleResolveScrollViewIfNeeded(force: false)
        }

        private func scheduleResolveScrollViewIfNeeded(force: Bool) {
            guard window != nil else { return }
            if !force, let existing = lastResolvedScrollView, existing.window === window {
                return
            }
            guard !isResolveScheduled else { return }
            isResolveScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isResolveScheduled = false
                self.performResolveScrollViewIfNeeded()
            }
        }

        private func performResolveScrollViewIfNeeded() {
            guard let activeWindow = window else { return }
            // 1. 优先沿父视图链向上查找纵向滚动宿主（ScrollView）
            var cursor = superview
            while let current = cursor {
                if let sv = current as? UIScrollView, Self.isPrimaryVerticalScrollView(sv) {
                    if lastResolvedScrollView !== sv || sv.window === activeWindow {
                        lastResolvedScrollView = sv
                        onResolve?(sv)
                    }
                    return
                }
                cursor = current.superview
            }

            // 2. 可选：在近邻父容器的子视图树中查找纵向滚动宿主（List 外层兜底，限制最多向上 2 层防止越出当前控制器）
            if searchSiblings {
                var host = superview
                for _ in 0..<2 {
                    guard let container = host else { break }
                    if let found = Self.findVerticalScrollView(in: container, depth: 0) {
                        lastResolvedScrollView = found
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

// MARK: - Wenku8_Flutter 同款物理渐进高斯模糊引擎（CABackdropLayer 纯高斯优先，自动降级单层 Material）

#if canImport(UIKit)
private enum PureGaussianBackdropFactory {
    private static let backdropClass: CALayer.Type? = NSClassFromString("CABackdropLayer") as? CALayer.Type
    private static let filterClass: NSObject.Type? = NSClassFromString("CAFilter") as? NSObject.Type

    static func makeBackdropLayer() -> CALayer? {
        guard let cls = backdropClass else { return nil }
        let layer = cls.init()
        // 仅在当前 App 窗口内采集下层视图，避免 cross-window 全局采样组在 Tab 切换脱离窗口后丢失或串台
        if layer.responds(to: NSSelectorFromString("setWindowServerAware:")) {
            layer.setValue(NSNumber(value: false), forKey: "windowServerAware")
        }
        if layer.responds(to: NSSelectorFromString("setScale:")) {
            layer.setValue(NSNumber(value: 1.0), forKey: "scale")
        }
        if layer.responds(to: NSSelectorFromString("setEnabled:")) {
            layer.setValue(NSNumber(value: true), forKey: "enabled")
        }
        return layer
    }

    static func makeGaussianFilter(radius: Double) -> NSObject? {
        guard let cls = filterClass else { return nil }

        // 注意：CAFilter 是 QuartzCore 类，不具备 CIFilter 的 -inputKeys，也不能用 setInputRadius: 判断；
        // 通过 +filterTypes 核验系统支持 "gaussianBlur" 后再用 KVC 写入 inputRadius / inputNormalizeEdges
        let filterTypesSel = NSSelectorFromString("filterTypes")
        if let typesMethod = class_getClassMethod(cls, filterTypesSel) {
            typealias TypesGetter = @convention(c) (AnyClass, Selector) -> NSArray?
            let getTypes = unsafeBitCast(method_getImplementation(typesMethod), to: TypesGetter.self)
            if let supported = getTypes(cls, filterTypesSel) as? [String],
               !supported.contains("gaussianBlur") {
                return nil
            }
        }

        let selector = NSSelectorFromString("filterWithType:")
        guard let method = class_getClassMethod(cls, selector) else {
            return nil
        }
        typealias FilterFactory = @convention(c) (AnyClass, Selector, NSString) -> NSObject?
        let fn = unsafeBitCast(method_getImplementation(method), to: FilterFactory.self)
        guard let filter = fn(cls, selector, "gaussianBlur" as NSString) else {
            return nil
        }

        if filter.responds(to: NSSelectorFromString("type")),
           let filterType = filter.value(forKey: "type") as? String,
           filterType != "gaussianBlur" {
            return nil
        }

        if filter.responds(to: NSSelectorFromString("setDefaults")) {
            filter.perform(NSSelectorFromString("setDefaults"))
        }
        filter.setValue(NSNumber(value: max(0.0, radius)), forKey: "inputRadius")
        filter.setValue(NSNumber(value: true), forKey: "inputNormalizeEdges")
        return filter
    }
}

private struct ProgressiveBlurBackdropRepresentable: UIViewRepresentable {
    let isDark: Bool
    let blurRadius: Double
    let featherHeight: CGFloat
    let coveredContentHeight: CGFloat
    let plateauContentRatio: CGFloat
    let safeEdgePlateauScale: CGFloat
    let fromBottom: Bool
    let isVisible: Bool

    func makeUIView(context: Context) -> ProgressiveBlurContainerUIView {
        let view = ProgressiveBlurContainerUIView()
        view.configure(
            isDark: isDark,
            blurRadius: blurRadius,
            featherHeight: featherHeight,
            coveredContentHeight: coveredContentHeight,
            plateauContentRatio: plateauContentRatio,
            safeEdgePlateauScale: safeEdgePlateauScale,
            fromBottom: fromBottom,
            isVisible: isVisible,
            animated: false
        )
        return view
    }

    func updateUIView(_ uiView: ProgressiveBlurContainerUIView, context: Context) {
        uiView.configure(
            isDark: isDark,
            blurRadius: blurRadius,
            featherHeight: featherHeight,
            coveredContentHeight: coveredContentHeight,
            plateauContentRatio: plateauContentRatio,
            safeEdgePlateauScale: safeEdgePlateauScale,
            fromBottom: fromBottom,
            isVisible: isVisible,
            animated: true
        )
    }

    static func dismantleUIView(_ uiView: ProgressiveBlurContainerUIView, coordinator: ()) {
        uiView.teardown()
    }
}

private final class ProgressiveBlurContainerUIView: UIView {
    // 主路径：CABackdropLayer + CAFilter("gaussianBlur")（零白色 Material 乳化遮罩）
    private var backdropLayer: CALayer?
    private var gaussianFilter: NSObject?
    private var pureMaskLayer: CAGradientLayer?
    private var usesPureBackdrop = false

    // 兜底降级路径：100% 公开 API 单层 UIVisualEffectView（仅当 CABackdropLayer 不可用时启用）
    private var fallbackEffectView: UIVisualEffectView?
    private var fallbackMaskLayer: CAGradientLayer?
    private var fallbackAnimator: UIViewPropertyAnimator?
    private var needsFallbackRebuild = false
    private var activeObserver: NSObjectProtocol?

    private var currentIsDark: Bool?
    private var blurRadius: Double = 8.0
    private var featherHeight: CGFloat = 56
    private var coveredContentHeight: CGFloat = 0
    private var plateauContentRatio: CGFloat = 0.0
    private var safeEdgePlateauScale: CGFloat = 1.0
    private var fromBottom: Bool = false
    private var currentVisible = false
    private var currentEffectiveVisible = false
    private var visibilityGeneration: UInt = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = true
        layer.allowsGroupOpacity = false

        setupBackdropEngine()

        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            if !self.usesPureBackdrop, let isDark = self.currentIsDark {
                self.rebuildFallbackAnimator(isDark: isDark)
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupBackdropEngine() {
        if let backdrop = PureGaussianBackdropFactory.makeBackdropLayer(),
           let filter = PureGaussianBackdropFactory.makeGaussianFilter(radius: blurRadius) {
            backdrop.backgroundColor = UIColor.clear.cgColor
            backdrop.allowsGroupOpacity = false
            let mask = CAGradientLayer()
            mask.startPoint = CGPoint(x: 0.5, y: 0.0)
            mask.endPoint = CGPoint(x: 0.5, y: 1.0)
            mask.opacity = 0.0
            backdrop.mask = mask
            backdrop.filters = blurRadius > 0.05 ? [filter] : []
            backdrop.isHidden = true
            layer.addSublayer(backdrop)

            self.backdropLayer = backdrop
            self.gaussianFilter = filter
            self.pureMaskLayer = mask
            self.usesPureBackdrop = true
            return
        }

        // 运行时无法加载 CABackdropLayer 时自动降级至单层系统效果
        let effectView = UIVisualEffectView(effect: nil)
        effectView.isUserInteractionEnabled = false
        effectView.backgroundColor = .clear
        effectView.alpha = 0
        let mask = CAGradientLayer()
        mask.startPoint = CGPoint(x: 0.5, y: 0.0)
        mask.endPoint = CGPoint(x: 0.5, y: 1.0)
        effectView.layer.mask = mask
        addSubview(effectView)

        self.fallbackEffectView = effectView
        self.fallbackMaskLayer = mask
        self.usesPureBackdrop = false
    }

    func configure(
        isDark: Bool,
        blurRadius: Double,
        featherHeight: CGFloat,
        coveredContentHeight: CGFloat,
        plateauContentRatio: CGFloat,
        safeEdgePlateauScale: CGFloat,
        fromBottom: Bool,
        isVisible: Bool,
        animated: Bool
    ) {
        let clampedBlur = min(max(blurRadius, 0.0), 24.0)
        let clampedSafeScale = min(max(safeEdgePlateauScale, 0.0), 1.0)
        let effectiveVisible = isVisible && clampedBlur > 0.05
        let styleChanged = (currentIsDark != isDark)
        let blurChanged = abs(self.blurRadius - clampedBlur) > 0.01
        let geometryChanged = (self.fromBottom != fromBottom)
            || abs(self.featherHeight - featherHeight) > 0.5
            || abs(self.coveredContentHeight - coveredContentHeight) > 0.5
            || abs(self.plateauContentRatio - plateauContentRatio) > 0.01
            || abs(self.safeEdgePlateauScale - clampedSafeScale) > 0.01
        let visibilityChanged = (self.currentVisible != isVisible) || (self.currentEffectiveVisible != effectiveVisible)

        self.currentIsDark = isDark
        self.blurRadius = clampedBlur
        self.featherHeight = featherHeight
        self.coveredContentHeight = coveredContentHeight
        self.plateauContentRatio = min(max(plateauContentRatio, 0.0), 1.0)
        self.safeEdgePlateauScale = clampedSafeScale
        self.fromBottom = fromBottom
        self.currentVisible = isVisible
        self.currentEffectiveVisible = effectiveVisible

        if usesPureBackdrop {
            if blurChanged {
                updatePureBlurRadius()
            }
            if visibilityChanged || !animated || blurChanged {
                syncPureVisibility(isVisible: effectiveVisible, animated: animated)
            }
        } else {
            if styleChanged || fallbackAnimator == nil || fallbackAnimator?.state == .stopped {
                rebuildFallbackAnimator(isDark: isDark)
            } else if blurChanged {
                fallbackAnimator?.fractionComplete = Self.fallbackFraction(for: clampedBlur)
            }
            if visibilityChanged || !animated || blurChanged {
                let targetAlpha: CGFloat = effectiveVisible ? 1.0 : 0.0
                if animated && window != nil {
                    UIView.animate(withDuration: 0.20, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
                        self.fallbackEffectView?.alpha = targetAlpha
                    }
                } else {
                    fallbackEffectView?.alpha = targetAlpha
                }
            }
        }

        if styleChanged || geometryChanged {
            setNeedsLayout()
        }
    }

    private func updatePureBlurRadius() {
        guard let backdrop = backdropLayer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if blurRadius > 0.05, let freshFilter = PureGaussianBackdropFactory.makeGaussianFilter(radius: blurRadius) {
            gaussianFilter = freshFilter
            backdrop.filters = [freshFilter]
        } else {
            backdrop.filters = []
        }
        CATransaction.commit()
    }

    private func syncPureVisibility(isVisible: Bool, animated: Bool) {
        guard let backdrop = backdropLayer, let mask = pureMaskLayer else { return }
        visibilityGeneration &+= 1
        let token = visibilityGeneration
        let targetOpacity: Float = isVisible ? 1.0 : 0.0

        if isVisible {
            backdrop.isHidden = false
        }

        if animated && window != nil {
            let fromOpacity = mask.presentation()?.opacity ?? mask.opacity
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            mask.opacity = targetOpacity
            CATransaction.commit()

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = fromOpacity
            fade.toValue = targetOpacity
            fade.duration = 0.20
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            mask.add(fade, forKey: "progressiveBlurFade")

            if !isVisible {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
                    guard let self, self.visibilityGeneration == token, !self.currentEffectiveVisible else { return }
                    self.backdropLayer?.isHidden = true
                }
            }
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            mask.removeAnimation(forKey: "progressiveBlurFade")
            mask.opacity = targetOpacity
            backdrop.isHidden = !isVisible
            CATransaction.commit()
        }
    }

    private static func fallbackFraction(for blurRadius: Double) -> CGFloat {
        // 将 Wenku8 0~24 模糊度平滑映射到单层 Material fraction（默认 8 -> ~0.46，避免过白厚雾）
        let normalized = min(max(blurRadius / 24.0, 0.0), 1.0)
        return CGFloat(pow(normalized, 0.72))
    }

    private func rebuildFallbackAnimator(isDark: Bool) {
        fallbackAnimator?.stopAnimation(true)
        fallbackAnimator = nil
        guard let effectView = fallbackEffectView else { return }
        guard window != nil, bounds.height > 1 else {
            needsFallbackRebuild = true
            return
        }
        needsFallbackRebuild = false
        let style: UIBlurEffect.Style = isDark ? .systemUltraThinMaterialDark : .systemUltraThinMaterialLight
        effectView.effect = nil
        let anim = UIViewPropertyAnimator(duration: 1.0, curve: .linear) {
            effectView.effect = UIBlurEffect(style: style)
        }
        anim.pausesOnCompletion = true
        anim.startAnimation()
        anim.pauseAnimation()
        anim.fractionComplete = Self.fallbackFraction(for: blurRadius)
        fallbackAnimator = anim
    }

    func teardown() {
        fallbackAnimator?.stopAnimation(true)
        fallbackAnimator = nil
        if let observer = activeObserver {
            NotificationCenter.default.removeObserver(observer)
            activeObserver = nil
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        if usesPureBackdrop {
            // 切出 Tab / 推入子页脱离窗口再切回时，重同步 CABackdropLayer 激活态、高斯半径与 mask 透明度
            if let backdrop = backdropLayer {
                if backdrop.responds(to: NSSelectorFromString("setEnabled:")) {
                    backdrop.setValue(NSNumber(value: true), forKey: "enabled")
                }
            }
            updatePureBlurRadius()
            syncPureVisibility(isVisible: currentEffectiveVisible, animated: false)
        } else {
            fallbackEffectView?.alpha = currentEffectiveVisible ? 1.0 : 0.0
            if let isDark = currentIsDark {
                rebuildFallbackAnimator(isDark: isDark)
            }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        guard bounds.width > 0, h > 1 else { return }

        if !usesPureBackdrop, needsFallbackRebuild, let isDark = currentIsDark {
            rebuildFallbackAnimator(isDark: isDark)
        }

        let safeEdge = max(0, h - featherHeight - coveredContentHeight)
        let coreEnd = safeEdge * safeEdgePlateauScale + coveredContentHeight * plateauContentRatio
        let plateauRatio = min(0.92, max(0.04, coreEnd / h))
        let (colors, locations) = Self.smoothstepStops(plateau: plateauRatio)
        let startPt = fromBottom ? CGPoint(x: 0.5, y: 1.0) : CGPoint(x: 0.5, y: 0.0)
        let endPt = fromBottom ? CGPoint(x: 0.5, y: 0.0) : CGPoint(x: 0.5, y: 1.0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if usesPureBackdrop {
            backdropLayer?.frame = bounds
            pureMaskLayer?.frame = bounds
            pureMaskLayer?.startPoint = startPt
            pureMaskLayer?.endPoint = endPt
            pureMaskLayer?.colors = colors
            pureMaskLayer?.locations = locations
        } else {
            fallbackEffectView?.frame = bounds
            fallbackMaskLayer?.frame = bounds
            fallbackMaskLayer?.startPoint = startPt
            fallbackMaskLayer?.endPoint = endPt
            fallbackMaskLayer?.colors = colors
            fallbackMaskLayer?.locations = locations
        }
        CATransaction.commit()
    }

    /// 100% 复刻 Wenku8_Flutter EasyScrollEdge._ScrollEdgeFade：
    /// 0 -> plateau 保持满模糊 alpha=1.0；plateau -> 1.0 使用 Smoothstep (1 - x²(3 - 2x)) 平滑淡出至透明
    private static func smoothstepStops(plateau: CGFloat) -> ([CGColor], [NSNumber]) {
        var colors: [CGColor] = [
            UIColor.black.cgColor,
            UIColor.black.cgColor,
        ]
        var locs: [NSNumber] = [
            0.0,
            NSNumber(value: Double(plateau)),
        ]
        let steps = 10
        for i in 1...steps {
            let x = CGFloat(i) / CGFloat(steps)
            let alpha = max(0.0, 1.0 - (x * x * (3.0 - 2.0 * x)))
            let loc = plateau + (1.0 - plateau) * x
            colors.append(UIColor.black.withAlphaComponent(alpha).cgColor)
            locs.append(NSNumber(value: Double(loc)))
        }
        return (colors, locs)
    }
}
#endif

/// 100% 照搬 Wenku8_Flutter `FrostedHeader` + `EasyScrollEdge` 顶部渐进高斯模糊：
/// - 默认使用零白色雾化层的纯正高斯核（CABackdropLayer + gaussianBlur），彻底消除 Material 灰白糊底
/// - plateau 仅锁住顶部安全区，经主标题下方 56pt 超长 Smoothstep 柔顺渐隐
/// - 仅叠一层极克制的 `0.055`（5.5%）顶缘纯黑微阴影压边，完美托住状态栏与标题
public struct ProgressiveTopEdgeBlurView: View {
    @ObservedObject private var glassAppearance = AppGlassAppearance.shared

    /// 主覆盖区底缘下方额外向下羽化的高度（pt，对齐 Wenku8 FrostedHeader.featherHeight = 56）
    public var featherHeight: CGFloat
    /// 额外覆盖的常驻主标题或工具区高度（pt，0 表示仅覆盖安全区 + featherHeight）
    public var coveredContentHeight: CGFloat
    /// 高原满模糊区覆盖 `coveredContentHeight` 的比例（0.0 完全对齐 Wenku8 FrostedHeader；0.84 适合展开工具栏）
    public var plateauContentRatio: CGFloat
    /// 安全区高度计入满模糊高原的比例（顶部为 1.0；底部 DockUnderlay 为 0.42 仅覆盖底槽并穿过 Tab 胶囊柔顺渐隐）
    public var safeEdgePlateauScale: CGFloat
    /// 边缘微弱渐隐黑纱浓度（顶部 0.055；底部 DockUnderlay 对齐 Wenku8 DockLayout.edgeShadeOpacity = 0.085）
    public var shadeOpacity: Double
    /// 是否覆盖外部预览用模糊度（nil 时实时读取全局 `appGlassBlur` 设置，默认 8）
    public var blurRadiusOverride: Double?
    /// 是否延伸覆盖系统边缘安全区（导航栏/底栏默认 true；设置页内嵌预览卡片传 false）
    public var ignoresTopSafeArea: Bool
    /// 是否从屏幕底部向上渐隐（false 为顶部 FrostedHeader；true 为底部 DockUnderlay）
    public var fromBottom: Bool
    /// 是否显示（内部驱动渐显渐隐，无闪屏断层）
    public var isVisible: Bool

    @Environment(\.colorScheme) private var colorScheme

    public init(
        featherHeight: CGFloat = 56,
        coveredContentHeight: CGFloat = 0,
        plateauContentRatio: CGFloat = 0.0,
        safeEdgePlateauScale: CGFloat = 1.0,
        shadeOpacity: Double = 0.055,
        blurRadiusOverride: Double? = nil,
        ignoresTopSafeArea: Bool = true,
        fromBottom: Bool = false,
        isVisible: Bool = true
    ) {
        self.featherHeight = featherHeight
        self.coveredContentHeight = coveredContentHeight
        self.plateauContentRatio = plateauContentRatio
        self.safeEdgePlateauScale = safeEdgePlateauScale
        self.shadeOpacity = shadeOpacity
        self.blurRadiusOverride = blurRadiusOverride
        self.ignoresTopSafeArea = ignoresTopSafeArea
        self.fromBottom = fromBottom
        self.isVisible = isVisible
    }

    public var body: some View {
        let isDark = (colorScheme == .dark)
        let activeBlur = min(max(blurRadiusOverride ?? glassAppearance.blurRadius, 0.0), 24.0)
        let bodyHeight = max(1, coveredContentHeight + featherHeight)

        Color.clear
            .frame(height: bodyHeight)
            .frame(maxWidth: .infinity)
            .background(backdropGeometryView(bodyHeight: bodyHeight, activeBlur: activeBlur, isDark: isDark))
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func backdropGeometryView(bodyHeight: CGFloat, activeBlur: Double, isDark: Bool) -> some View {
        let reader = GeometryReader { geo in
            let totalHeight = max(1, geo.size.height)
            let safeEdge = max(0, totalHeight - bodyHeight)
            let plateauRatio = min(
                0.92,
                max(0.04, (safeEdge * safeEdgePlateauScale + coveredContentHeight * plateauContentRatio) / totalHeight)
            )
            let gradStart: UnitPoint = fromBottom ? .bottom : .top
            let gradEnd: UnitPoint = fromBottom ? .top : .bottom

            ZStack {
                #if canImport(UIKit)
                ProgressiveBlurBackdropRepresentable(
                    isDark: isDark,
                    blurRadius: activeBlur,
                    featherHeight: featherHeight,
                    coveredContentHeight: coveredContentHeight,
                    plateauContentRatio: plateauContentRatio,
                    safeEdgePlateauScale: safeEdgePlateauScale,
                    fromBottom: fromBottom,
                    isVisible: isVisible
                )
                #else
                Rectangle()
                    .fill(Material.ultraThin)
                    .mask(
                        LinearGradient(
                            stops: Self.smoothstepMaskStops(plateau: plateauRatio, end: 1.0),
                            startPoint: gradStart,
                            endPoint: gradEnd
                        )
                    )
                    .opacity(isVisible && activeBlur > 0.05 ? 1 : 0)
                #endif

                // 照搬 Wenku8_Flutter DockLayout.topEdgeShadeOpacity (0.055) / edgeShadeOpacity (0.085)
                if shadeOpacity > 0 && activeBlur > 0.05 {
                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(shadeOpacity), location: 0.0),
                            .init(color: Color.black.opacity(shadeOpacity), location: plateauRatio),
                            .init(color: Color.clear, location: 1.0),
                        ],
                        startPoint: gradStart,
                        endPoint: gradEnd
                    )
                    .opacity(isVisible ? 1 : 0)
                    .animation(.easeInOut(duration: 0.20), value: isVisible)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        if ignoresTopSafeArea {
            reader.ignoresSafeArea(edges: fromBottom ? .bottom : .top)
        } else {
            reader
        }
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
}

/// 100% 照搬 Wenku8_Flutter `DockUnderlay`（底部悬浮栏下方的纯高斯渐进柔焦垫层）：
/// - 绘于滚动列表之上、系统底部悬浮 TabBar 之下，指针完全透传（不拦截点击或滑动）
/// - 满模糊区覆盖 Home Indicator 槽位（safeBottom × 0.42），穿过悬浮 TabBar 胶囊并向上延展 16pt Smoothstep 消散
/// - 联动设置页「模糊度 (0~24)」滑块与 DockLayout.edgeShadeOpacity (0.085) 极轻底缘暗角
public struct DockUnderlay: View {
    public var featherAboveSafeArea: CGFloat
    public var safeAreaPlateauFraction: CGFloat
    public var shadeOpacity: Double
    public var isVisible: Bool

    public init(
        featherAboveSafeArea: CGFloat = 16,
        safeAreaPlateauFraction: CGFloat = 0.42,
        shadeOpacity: Double = 0.085,
        isVisible: Bool = true
    ) {
        self.featherAboveSafeArea = featherAboveSafeArea
        self.safeAreaPlateauFraction = safeAreaPlateauFraction
        self.shadeOpacity = shadeOpacity
        self.isVisible = isVisible
    }

    public var body: some View {
        if AppDesignStyle.usesLiquidGlass {
            ProgressiveTopEdgeBlurView(
                featherHeight: featherAboveSafeArea,
                coveredContentHeight: 0,
                plateauContentRatio: 0.0,
                safeEdgePlateauScale: safeAreaPlateauFraction,
                shadeOpacity: shadeOpacity,
                fromBottom: true,
                isVisible: isVisible
            )
        }
    }
}

// MARK: - 两段式悬浮吸顶顶栏（保留大标题行，独立收起搜索框与筛选区）

/// 将顶部区块拆分为「常驻主标题行」与「可收起次级工具区」：
/// - 顶部静止态：背景完全透明，完整展示主标题 + 搜索框 + 来源/分类/分组条
/// - 展开微滚态 / 吸顶收起态：统一复用单一 Wenku8 通透渐进高斯钟罩，零白雾衬底与生硬分割线
public struct CollapsibleTwoStageTopBarOverlay<Masthead: View, Tray: View>: View {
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
        let collapsed = controller.isCollapsed && !controller.forceExpanded
        let isBackdropVisible = collapsed || controller.isScrolledPastTop
        let activeCoveredHeight = collapsed ? measuredMastheadHeight : max(measuredMastheadHeight, expandedHeight)
        let activePlateauRatio: CGFloat = collapsed ? 0.0 : 0.84

        ZStack(alignment: .top) {
            // 单一 Wenku8 通透渐进高斯钟罩：吸顶与展开态无缝共享，绝无重叠采样或白雾塑料底板
            ProgressiveTopEdgeBlurView(
                featherHeight: 56,
                coveredContentHeight: activeCoveredHeight,
                plateauContentRatio: activePlateauRatio,
                isVisible: isBackdropVisible
            )

            // 主标题行 + 可折叠次级工具区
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
