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

    /// 顶栏实时测得高度（用于判断滚动位置是否已回到顶部占位区）
    public var headerHeight: CGFloat = 150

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
    public func attachIfNeeded(to scrollView: UIScrollView) {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), AppDesignStyle.usesLiquidGlass {
            scrollView.topEdgeEffect.isHidden = false
            scrollView.topEdgeEffect.style = .soft
        }
        #endif
        scrollView.scrollsToTop = true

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

// MARK: - 通用悬浮可收起顶栏包裹层

/// 将顶部多行区块（标题 + 搜索框 + 筛选条）作为悬浮平面叠放在滚动内容上方：
/// - 在列表顶端时背景透明，自然透出纸墨网格底纹
/// - 向下浏览收起时整块平滑上移隐藏：iOS 26 直接呈现系统原生透明渐隐液态钟罩，iOS 15 保留状态栏轻量雾化衬底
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
            // iOS 26 交由系统原生 topEdgeEffect 透明液态钟罩处理；仅在 iOS 15 兼容模式下保留现有状态栏雾化衬底
            if !AppDesignStyle.usesLiquidGlass {
                Color.clear
                    .frame(height: 0)
                    .frame(maxWidth: .infinity)
                    .background(
                        ZStack {
                            Rectangle()
                                .fill(Material.ultraThin)
                            if palette.isArchive {
                                palette.pageStart.opacity(0.84)
                            }
                        }
                        .opacity(collapsed ? 0.94 : 0)
                        .ignoresSafeArea(edges: .top)
                    )
                    .allowsHitTesting(false)
            }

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
