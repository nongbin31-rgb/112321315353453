import SwiftUI
import UIKit

/// 非响应式预览图引用容器（避免条漫滑过每一页更新预览图时触发整个 ReaderView 与 ForEach 重求值）
@MainActor
private final class PreviewImageHolder {
    var image: UIImage?
    nonisolated init() {}
}

/// 条漫单页实测高宽比缓存（非响应式引用容器：避免每加载一张图片触发整个 ReaderView / LazyVStack 全量重绘）
@MainActor
private final class WebtoonAspectRatioCache {
    private var ratios: [String: CGFloat] = [:]

    nonisolated init() {}

    func ratio(for pageID: String) -> CGFloat? {
        ratios[pageID]
    }

    func resolvedRatio(for page: MangaPage) -> CGFloat? {
        if let cached = ratios[page.id], cached > 0 {
            return cached
        }
        if let knownSize = OnlineImageLoader.shared.cachedImageSize(for: page.imageURL),
           knownSize.width > 0, knownSize.height > 0 {
            let aspect = knownSize.height / knownSize.width
            if aspect.isFinite, aspect > 0 {
                ratios[page.id] = aspect
                return aspect
            }
        }
        return nil
    }

    func record(pageID: String, imageSize: CGSize) {
        guard imageSize.width > 0, imageSize.height > 0 else { return }
        let aspect = imageSize.height / imageSize.width
        guard aspect.isFinite, aspect > 0 else { return }
        ratios[pageID] = aspect
    }

    func clear() {
        ratios.removeAll()
    }

    func pageHeight(for page: MangaPage, contentWidth: CGFloat, scale: CGFloat) -> CGFloat {
        guard contentWidth > 0 else { return 480 }
        if let ratio = resolvedRatio(for: page), ratio > 0 {
            return Self.alignedHeight(contentWidth: contentWidth, aspectRatio: ratio, scale: scale)
        }
        return max(480, ceil(contentWidth * 1.35))
    }

    /// 纯数值累加前序页面高度与页间距，为条漫纸纹提供确定性纵向相位（彻底免除子 Cell 内 GeometryReader(.named) 布局环路）
    func cumulativeOffsetY(
        beforePageIndex targetIndex: Int,
        pages: [MangaPage],
        contentWidth: CGFloat,
        scale: CGFloat,
        pageSpacing: CGFloat = 0
    ) -> CGFloat {
        guard targetIndex > 0, contentWidth > 0, !pages.isEmpty else { return 0 }
        let upperBound = min(targetIndex, pages.count)
        var sum: CGFloat = 0
        for idx in 0..<upperBound {
            sum += pageHeight(for: pages[idx], contentWidth: contentWidth, scale: scale)
        }
        if pageSpacing > 0 {
            sum += CGFloat(upperBound) * pageSpacing
        }
        return sum
    }

    /// 占位高度与真实图片渲染高度共享同一物理像素对齐公式，确保占位/实图切换 0 像素高度跳变
    nonisolated static func alignedHeight(contentWidth: CGFloat, aspectRatio: CGFloat, scale: CGFloat) -> CGFloat {
        let safeScale = max(scale, 1.0)
        let pixelSize = 1.0 / safeScale
        let rawHeight = contentWidth * aspectRatio
        return max(pixelSize, ceil(rawHeight * safeScale) / safeScale)
    }
}

/// 条漫视口实时阅读位置快照（纯 UIKit 坐标矩阵采样，零 GeometryReader、零布局环路）
private struct WebtoonViewportSnapshot: Equatable {
    /// 视口阅读焦点线（顶边向下约 26%）命中的图片页码，驱动进度条与预载器
    let focusPageIndex: Int
    /// 视口顶边命中的图片页码，作为精确续读基准页
    let topAnchorPageIndex: Int
    /// 视口顶边在该图片内部的归一化纵向比例（0.0 ~ 1.0）
    let topPageOffsetRatio: Double
    /// 视口底边是否已真正抵达整话末尾区域
    let isAtBottom: Bool
}

/// 底层 UIScrollView KVO 节流桥接盒（避免 120Hz 滚动期间每帧创建异步任务，同时监听 contentSize 变化支撑锚点锁定）
private final class WebtoonScrollObserverBox {
    private var offsetObservation: NSKeyValueObservation?
    private var contentSizeObservation: NSKeyValueObservation?
    private var lastSampleTime: CFTimeInterval = 0
    private var lastVelocityTime: CFTimeInterval = 0
    private var lastOffsetY: CGFloat = 0
    private var lastObservedContentHeight: CGFloat = 0
    private var trailingWorkItem: DispatchWorkItem?
    private var hasReportedTouchInDrag = false

    func bind(
        to scrollView: UIScrollView,
        onManualTouch: @escaping () -> Void,
        onThrottledSample: @escaping () -> Void,
        onScrollSettled: @escaping () -> Void,
        onContentSizeChanged: @escaping () -> Void
    ) {
        offsetObservation?.invalidate()
        contentSizeObservation?.invalidate()
        trailingWorkItem?.cancel()
        lastSampleTime = 0
        lastVelocityTime = CACurrentMediaTime()
        lastOffsetY = scrollView.contentOffset.y
        lastObservedContentHeight = scrollView.contentSize.height
        hasReportedTouchInDrag = false

        contentSizeObservation = scrollView.observe(\.contentSize, options: [.new]) { [weak self] sv, _ in
            guard let self else { return }
            let newH = sv.contentSize.height
            guard abs(newH - self.lastObservedContentHeight) > 1.0 else { return }
            self.lastObservedContentHeight = newH
            DispatchQueue.main.async {
                onContentSizeChanged()
            }
        }

        offsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
            guard let self else { return }
            let now = CACurrentMediaTime()
            let curY = sv.contentOffset.y
            let deltaY = abs(curY - self.lastOffsetY)
            let dt = max(now - self.lastVelocityTime, 0.004)
            let velocityPtPerSec = deltaY / CGFloat(dt)

            if deltaY > 0.5 || dt >= 0.032 {
                self.lastOffsetY = curY
                self.lastVelocityTime = now
            }

            if deltaY > 0.5 {
                ReaderScrollActivityGate.shared.reportScrollActivity(
                    isTrackingOrDragging: sv.isTracking || sv.isDragging,
                    isDecelerating: sv.isDecelerating,
                    velocityPtPerSec: velocityPtPerSec
                )
            }

            if sv.isTracking || sv.isDragging {
                if !self.hasReportedTouchInDrag {
                    self.hasReportedTouchInDrag = true
                    DispatchQueue.main.async {
                        onManualTouch()
                    }
                }
            } else {
                self.hasReportedTouchInDrag = false
            }

            if now - self.lastSampleTime >= 0.085 {
                self.lastSampleTime = now
                DispatchQueue.main.async {
                    onThrottledSample()
                }
            }

            self.trailingWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.lastSampleTime = CACurrentMediaTime()
                ReaderScrollActivityGate.shared.reportScrollActivity(
                    isTrackingOrDragging: sv.isTracking || sv.isDragging,
                    isDecelerating: false,
                    velocityPtPerSec: 0
                )
                onThrottledSample()
                if !sv.isTracking && !sv.isDragging {
                    onScrollSettled()
                }
            }
            self.trailingWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }
    }

    func invalidate() {
        offsetObservation?.invalidate()
        offsetObservation = nil
        contentSizeObservation?.invalidate()
        contentSizeObservation = nil
        trailingWorkItem?.cancel()
        trailingWorkItem = nil
        ReaderScrollActivityGate.shared.reset()
    }

    deinit {
        invalidate()
    }
}

/// 条漫视口精确追踪、持久锚点锁与上方增高补偿器（非 ObservableObject，绝不引发 SwiftUI 全量重排）
@MainActor
private final class WebtoonViewportTracker {
    struct ActiveRestoreAnchor {
        let pageIndex: Int
        let offsetRatio: Double
        let armedAt: CFTimeInterval
        var hasAlignedWithRealHeight: Bool
        var hasNotifiedAlignment: Bool
    }

    private final class WeakPageViewBox {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }

    private weak var scrollView: UIScrollView?
    private let observerBox = WebtoonScrollObserverBox()
    private var pageViews: [Int: WeakPageViewBox] = [:]
    private var lastKnownPageHeights: [Int: CGFloat] = [:]
    private var resolvedRealHeightPages: Set<Int> = []
    private var restoreAnchorReleaseTask: Task<Void, Never>?
    private var isApplyingProgrammaticOffset = false

    var totalPages: Int = 0
    var isSuppressed: Bool = false
    var onViewportChanged: ((WebtoonViewportSnapshot) -> Void)?
    var onScrollSettled: (() -> Void)?
    var onRestoreAnchorAligned: ((Int, Double, Bool) -> Void)?

    private(set) var latestSnapshot: WebtoonViewportSnapshot?
    private(set) var hasUserInteracted: Bool = false
    private(set) var activeRestoreAnchor: ActiveRestoreAnchor?

    nonisolated init() {}

    func resetForChapterChange() {
        restoreAnchorReleaseTask?.cancel()
        restoreAnchorReleaseTask = nil
        pageViews.removeAll()
        lastKnownPageHeights.removeAll()
        resolvedRealHeightPages.removeAll()
        latestSnapshot = nil
        hasUserInteracted = false
        activeRestoreAnchor = nil
        ReaderScrollActivityGate.shared.reset()
    }

    func prepareForRestore() {
        hasUserInteracted = false
    }

    func armRestoreAnchor(pageIndex: Int, offsetRatio: Double) {
        restoreAnchorReleaseTask?.cancel()
        restoreAnchorReleaseTask = nil
        guard !hasUserInteracted else {
            activeRestoreAnchor = nil
            return
        }
        let clamped = min(max(offsetRatio, 0.0), 1.0)
        activeRestoreAnchor = ActiveRestoreAnchor(
            pageIndex: pageIndex,
            offsetRatio: clamped,
            armedAt: CACurrentMediaTime(),
            hasAlignedWithRealHeight: false,
            hasNotifiedAlignment: false
        )
        scheduleRestoreAnchorExpiry(afterNanoseconds: 6_000_000_000)
    }

    func clearRestoreAnchor() {
        restoreAnchorReleaseTask?.cancel()
        restoreAnchorReleaseTask = nil
        activeRestoreAnchor = nil
    }

    private func scheduleRestoreAnchorExpiry(afterNanoseconds delay: UInt64) {
        restoreAnchorReleaseTask?.cancel()
        restoreAnchorReleaseTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.activeRestoreAnchor = nil
        }
    }

    func registerOrUpdatePageView(
        _ view: UIView,
        for pageIndex: Int,
        hasResolvedImageRatio: Bool,
        expectedHeight: CGFloat?
    ) {
        attachScrollViewIfNeeded(from: view)
        pageViews[pageIndex] = WeakPageViewBox(view)

        let currentHeight = view.bounds.height
        guard currentHeight > 1 else { return }

        // 严格确认该 Cell 的真实布局高度已真正生效，杜绝按旧占位高误消费恢复锚点
        let isLayoutSettledForTargetHeight: Bool = {
            guard hasResolvedImageRatio, let expectedHeight, expectedHeight > 1 else {
                return !hasResolvedImageRatio
            }
            return abs(currentHeight - expectedHeight) <= 1.5
        }()

        if hasResolvedImageRatio && isLayoutSettledForTargetHeight {
            resolvedRealHeightPages.insert(pageIndex)
        }

        let previousHeight = lastKnownPageHeights[pageIndex]
        if expectedHeight == nil || abs(currentHeight - (expectedHeight ?? currentHeight)) <= 1.5 {
            lastKnownPageHeights[pageIndex] = currentHeight
        }

        // 1. 恢复守护期：用户未手动交互且上方页面或目标页高度变更时，持续将视口重钉回精确锚点
        if var anchor = activeRestoreAnchor, !hasUserInteracted {
            if pageIndex <= anchor.pageIndex {
                let targetIsReal = resolvedRealHeightPages.contains(anchor.pageIndex)
                if applySubPageOffset(pageIndex: anchor.pageIndex, offsetRatio: anchor.offsetRatio) {
                    _ = captureImmediateSnapshot(totalPages: totalPages)
                    if targetIsReal {
                        anchor.hasAlignedWithRealHeight = true
                        let shouldNotify = !anchor.hasNotifiedAlignment
                        anchor.hasNotifiedAlignment = true
                        activeRestoreAnchor = anchor
                        // 真实高度首次就位后保留 2.0s 守护窗拦截上游异步加载顶偏，无后续变化即自动解除
                        scheduleRestoreAnchorExpiry(afterNanoseconds: 2_000_000_000)
                        if shouldNotify {
                            onRestoreAnchorAligned?(anchor.pageIndex, anchor.offsetRatio, true)
                        }
                    } else {
                        activeRestoreAnchor = anchor
                    }
                }
            }
            return
        }

        // 2. 常规阅读期：若视口上方的页面异步加载撑高或收缩，静默等量补偿 contentOffset.y，确保当前阅览画面 0px 跳动
        if !isSuppressed,
           let scrollView,
           !scrollView.isTracking,
           !scrollView.isDragging,
           !scrollView.isDecelerating,
           scrollView.contentOffset.y > 4,
           let prevH = previousHeight,
           prevH > 1,
           expectedHeight == nil || abs(currentHeight - (expectedHeight ?? currentHeight)) <= 1.5 {
            let deltaH = currentHeight - prevH
            if abs(deltaH) > 1.5 {
                let frameInScroll = view.convert(view.bounds, to: scrollView)
                if frameInScroll.maxY - deltaH <= scrollView.contentOffset.y + 4.0 {
                    let maxOffsetY = max(0, scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
                    let compensatedY = min(max(0, scrollView.contentOffset.y + deltaH), maxOffsetY)
                    if abs(scrollView.contentOffset.y - compensatedY) > 0.5 {
                        isApplyingProgrammaticOffset = true
                        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: compensatedY), animated: false)
                        isApplyingProgrammaticOffset = false
                    }
                }
            }
        }
    }

    private func attachScrollViewIfNeeded(from anchorView: UIView) {
        var current: UIView? = anchorView.superview
        var found: UIScrollView?
        while let candidate = current {
            if let sv = candidate as? UIScrollView {
                found = sv
                break
            }
            current = candidate.superview
        }
        guard let targetSV = found, targetSV !== scrollView else { return }
        if targetSV.contentInsetAdjustmentBehavior != .never {
            targetSV.contentInsetAdjustmentBehavior = .never
        }
        if targetSV.contentInset != .zero {
            targetSV.contentInset = .zero
        }
        if targetSV.bounces {
            targetSV.bounces = false
        }
        scrollView = targetSV
        observerBox.bind(
            to: targetSV,
            onManualTouch: { [weak self] in
                guard let self else { return }
                self.hasUserInteracted = true
                self.clearRestoreAnchor()
            },
            onThrottledSample: { [weak self] in
                guard let self, !self.isSuppressed, !self.isApplyingProgrammaticOffset else { return }
                if let snap = self.captureImmediateSnapshot(totalPages: self.totalPages) {
                    self.onViewportChanged?(snap)
                }
            },
            onScrollSettled: { [weak self] in
                guard let self, !self.isSuppressed, !self.isApplyingProgrammaticOffset else { return }
                self.onScrollSettled?()
            },
            onContentSizeChanged: { [weak self] in
                guard let self, !self.hasUserInteracted, var anchor = self.activeRestoreAnchor else { return }
                guard self.applySubPageOffset(pageIndex: anchor.pageIndex, offsetRatio: anchor.offsetRatio) else { return }
                _ = self.captureImmediateSnapshot(totalPages: self.totalPages)
                if self.resolvedRealHeightPages.contains(anchor.pageIndex) {
                    anchor.hasAlignedWithRealHeight = true
                    let shouldNotify = !anchor.hasNotifiedAlignment
                    anchor.hasNotifiedAlignment = true
                    self.activeRestoreAnchor = anchor
                    self.scheduleRestoreAnchorExpiry(afterNanoseconds: 2_000_000_000)
                    if shouldNotify {
                        self.onRestoreAnchorAligned?(anchor.pageIndex, anchor.offsetRatio, true)
                    }
                }
            }
        )
    }

    /// 将指定图片页内的归一化比例（0.0 ~ 1.0）转换为底层 UIScrollView 的精确纵向偏移
    @discardableResult
    func applySubPageOffset(pageIndex: Int, offsetRatio: Double) -> Bool {
        guard let scrollView,
              let view = pageViews[pageIndex]?.view,
              view.window != nil,
              view.bounds.height > 1 else {
            return false
        }
        scrollView.layoutIfNeeded()
        let frameInScroll = view.convert(view.bounds, to: scrollView)
        guard frameInScroll.height > 1, frameInScroll.minY.isFinite else {
            return false
        }
        let effectiveContentHeight = max(scrollView.contentSize.height, frameInScroll.maxY)
        let maxOffsetY = max(0, effectiveContentHeight - scrollView.bounds.height + scrollView.adjustedContentInset.bottom)
        let desiredY: CGFloat
        if offsetRatio >= 0.995 {
            desiredY = maxOffsetY
        } else {
            let clampedRatio = CGFloat(min(max(offsetRatio, 0.0), 0.995))
            desiredY = frameInScroll.minY + clampedRatio * frameInScroll.height
        }
        let finalY = min(max(0, desiredY), maxOffsetY)
        if abs(scrollView.contentOffset.y - finalY) > 0.5 {
            isApplyingProgrammaticOffset = true
            scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: finalY), animated: false)
            isApplyingProgrammaticOffset = false
        }
        return true
    }

    /// 立即同步采样当前视口精确阅读快照（微秒级纯 UIKit 坐标变换，可供退出/切话/退后台零延迟调用）
    @discardableResult
    func captureImmediateSnapshot(totalPages: Int) -> WebtoonViewportSnapshot? {
        guard let scrollView, totalPages > 0, scrollView.bounds.height > 1 else {
            return latestSnapshot
        }

        var visibleItems: [(index: Int, frame: CGRect)] = []
        visibleItems.reserveCapacity(pageViews.count)
        var staleKeys: [Int] = []

        for (index, box) in pageViews {
            guard let view = box.view else {
                staleKeys.append(index)
                continue
            }
            guard view.window != nil,
                  view.bounds.height > 1,
                  index >= 0,
                  index < totalPages else {
                continue
            }
            let rect = view.convert(view.bounds, to: scrollView)
            if rect.height > 1, rect.minY.isFinite {
                visibleItems.append((index, rect))
            }
        }
        for key in staleKeys {
            pageViews.removeValue(forKey: key)
        }

        guard !visibleItems.isEmpty else { return latestSnapshot }
        visibleItems.sort { $0.index < $1.index }

        let viewportTop = max(0, scrollView.contentOffset.y)
        let viewportHeight = scrollView.bounds.height
        let viewportBottom = scrollView.contentOffset.y + viewportHeight
        // 阅读焦点线：取视口顶边往下 26%（上限 180pt），消除 .onAppear 底边露头 1px 即跳页的偏差
        let focusY = viewportTop + min(viewportHeight * 0.26, 180)

        let isAtBottom: Bool
        if let lastItem = visibleItems.last, lastItem.index == totalPages - 1 {
            isAtBottom = viewportBottom >= (lastItem.frame.maxY - 16)
        } else {
            isAtBottom = false
        }

        let topItem = Self.resolveItem(containingOrNearestTo: viewportTop, in: visibleItems)
        let rawTopRatio = Double((viewportTop - topItem.frame.minY) / max(topItem.frame.height, 1))
        let clampedTopRatio = min(max(rawTopRatio, 0.0), 0.999)

        let focusIndex: Int
        if isAtBottom {
            focusIndex = totalPages - 1
        } else {
            focusIndex = Self.resolveItem(containingOrNearestTo: focusY, in: visibleItems).index
        }

        let snapshot = WebtoonViewportSnapshot(
            focusPageIndex: focusIndex,
            topAnchorPageIndex: isAtBottom ? (totalPages - 1) : topItem.index,
            topPageOffsetRatio: isAtBottom ? 1.0 : clampedTopRatio,
            isAtBottom: isAtBottom
        )
        latestSnapshot = snapshot
        return snapshot
    }

    private static func resolveItem(
        containingOrNearestTo targetY: CGFloat,
        in sortedItems: [(index: Int, frame: CGRect)]
    ) -> (index: Int, frame: CGRect) {
        for item in sortedItems {
            if targetY >= item.frame.minY && targetY < item.frame.maxY {
                return item
            }
        }
        var best = sortedItems[0]
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for item in sortedItems {
            let dist: CGFloat
            if targetY < item.frame.minY {
                dist = item.frame.minY - targetY
            } else {
                dist = targetY - item.frame.maxY
            }
            if dist < bestDistance {
                bestDistance = dist
                best = item
            }
        }
        return best
    }
}

/// 挂载于每个条漫切片底部的零开销 UIKit 几何锚点标签（不拦截手势、不触发任何 SwiftUI 状态与布局重算）
private struct WebtoonPageAnchorRepresentable: UIViewRepresentable {
    let pageIndex: Int
    let hasResolvedImageRatio: Bool
    let expectedHeight: CGFloat?
    let tracker: WebtoonViewportTracker

    func makeUIView(context: Context) -> WebtoonPageAnchorUIView {
        let view = WebtoonPageAnchorUIView()
        view.configure(
            pageIndex: pageIndex,
            hasResolvedImageRatio: hasResolvedImageRatio,
            expectedHeight: expectedHeight,
            tracker: tracker
        )
        return view
    }

    func updateUIView(_ uiView: WebtoonPageAnchorUIView, context: Context) {
        uiView.configure(
            pageIndex: pageIndex,
            hasResolvedImageRatio: hasResolvedImageRatio,
            expectedHeight: expectedHeight,
            tracker: tracker
        )
    }
}

private final class WebtoonPageAnchorUIView: UIView {
    private var pageIndex: Int = 0
    private var hasResolvedImageRatio: Bool = false
    private var expectedHeight: CGFloat?
    private weak var tracker: WebtoonViewportTracker?
    private var lastReportedHeight: CGFloat = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func isHeightMatchedForCurrentBounds() -> Bool {
        guard let expectedHeight, expectedHeight > 1 else {
            return true
        }
        return abs(bounds.height - expectedHeight) <= 1.5
    }

    func configure(
        pageIndex: Int,
        hasResolvedImageRatio: Bool,
        expectedHeight: CGFloat?,
        tracker: WebtoonViewportTracker
    ) {
        let stateChanged = (self.pageIndex != pageIndex)
            || (self.hasResolvedImageRatio != hasResolvedImageRatio)
            || (self.expectedHeight != expectedHeight)
        self.pageIndex = pageIndex
        self.hasResolvedImageRatio = hasResolvedImageRatio
        self.expectedHeight = expectedHeight
        self.tracker = tracker
        if window != nil && (stateChanged || abs(bounds.height - lastReportedHeight) > 0.5) && isHeightMatchedForCurrentBounds() {
            lastReportedHeight = bounds.height
            tracker.registerOrUpdatePageView(
                self,
                for: pageIndex,
                hasResolvedImageRatio: hasResolvedImageRatio,
                expectedHeight: expectedHeight
            )
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            lastReportedHeight = bounds.height
            tracker?.registerOrUpdatePageView(
                self,
                for: pageIndex,
                hasResolvedImageRatio: hasResolvedImageRatio,
                expectedHeight: expectedHeight
            )
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if window != nil && (abs(bounds.height - lastReportedHeight) > 0.5 || hasResolvedImageRatio) {
            lastReportedHeight = bounds.height
            tracker?.registerOrUpdatePageView(
                self,
                for: pageIndex,
                hasResolvedImageRatio: hasResolvedImageRatio,
                expectedHeight: expectedHeight
            )
        }
    }
}

/// 独立的右上角超分进度胶囊状态（与大图槽位解耦，百分比跳变时只局部重绘小胶囊，不触发整张长图重排）
@MainActor
private final class PageUpscaleBadgeState: ObservableObject {
    @Published var isUpscaling = false
    @Published var progress: String = ""
}

private struct WebtoonUpscaleBadgeView: View {
    @ObservedObject var state: PageUpscaleBadgeState
    let modelName: String

    private var expectedAnchorHeight: CGFloat? {
        guard contentWidth > 0 else { return nil }
        let scale = UIScreen.main.scale
        if let displayImage = slot.displayImage, displayImage.size.width > 0 {
            let lockedAspect = slot.lastMeasuredAspectRatio
                ?? aspectCache.resolvedRatio(for: page)
                ?? (displayImage.size.height / displayImage.size.width)
            return WebtoonAspectRatioCache.alignedHeight(
                contentWidth: contentWidth,
                aspectRatio: lockedAspect,
                scale: scale
            )
        }
        if slot.errorMessage != nil {
            return 260
        }
        if let ratio = slot.lastMeasuredAspectRatio ?? aspectCache.resolvedRatio(for: page), ratio > 0 {
            return WebtoonAspectRatioCache.alignedHeight(
                contentWidth: contentWidth,
                aspectRatio: ratio,
                scale: scale
            )
        }
        return nil
    }

    var body: some View {
        if state.isUpscaling {
            HStack(spacing: 6) {
                ProgressView().scaleEffect(0.75).tint(.white)
                Text(
                    ImageUpscalerModel.formatProgressBadgeText(
                        modelDisplayName: modelName,
                        scaleFactor: 2,
                        progress: state.progress,
                        compact: true
                    )
                )
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.75), in: Capsule())
            .padding(8)
        }
    }
}

@MainActor
private final class ReaderHUDStatusBox: ObservableObject {
    @Published var text: String = ""
}

private struct ReaderHUDSubtitleView: View {
    @ObservedObject var box: ReaderHUDStatusBox
    let fallbackText: String

    private var expectedAnchorHeight: CGFloat? {
        guard contentWidth > 0 else { return nil }
        let scale = UIScreen.main.scale
        if let displayImage = slot.displayImage, displayImage.size.width > 0 {
            let lockedAspect = slot.lastMeasuredAspectRatio
                ?? aspectCache.resolvedRatio(for: page)
                ?? (displayImage.size.height / displayImage.size.width)
            return WebtoonAspectRatioCache.alignedHeight(
                contentWidth: contentWidth,
                aspectRatio: lockedAspect,
                scale: scale
            )
        }
        if slot.errorMessage != nil {
            return 260
        }
        if let ratio = slot.lastMeasuredAspectRatio ?? aspectCache.resolvedRatio(for: page), ratio > 0 {
            return WebtoonAspectRatioCache.alignedHeight(
                contentWidth: contentWidth,
                aspectRatio: ratio,
                scale: scale
            )
        }
        return nil
    }

    var body: some View {
        Text(box.text.isEmpty ? fallbackText : box.text)
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.8))
            .lineLimit(1)
    }
}

/// 单页加载与超分状态模型（专供条漫长列表使用，最小化 @Published 属性消除无效 Cell 重建）
@MainActor
private final class ReaderPageSlot: ObservableObject {
    var originalImage: UIImage?
    var processed: ProcessedPageImage?
    @Published var displayImage: UIImage?
    @Published var errorMessage: String?
    var isLoading = true

    /// 独立进度胶囊状态盒：非 @Published，百分比更新不会导致所属整张长图 Cell 重建
    let badgeState = PageUpscaleBadgeState()

    /// 记住当前页已实测的真实高宽比（即使离开视口释放大图内存也保留，杜绝高度坍缩回默认占位高）
    private(set) var lastMeasuredAspectRatio: CGFloat?
    private(set) var isActivelyLoading = false

    private var lastMeasuredURL: String?
    private var currentLoadedURL: String?
    private var lastAppliedConfig: ImageUpscalerConfig?
    private var lastIsEnabled: Bool?
    private var lastAppliedFilterSignature: String?
    private var loadGeneration: UInt64 = 0
    private var isCurrentlyVisible = false
    private var pendingReleaseTask: Task<Void, Never>?

    init() {}

    /// 同步零 IO 内存预热构造：若 L1/L2 已将原图或超分图载入内存，第 0 帧直接上屏真实高度图片，
    /// 彻底消灭「先按 530pt 假占位排版 → 下一帧突变为真实高度」造成的触底布局震荡。
    init(
        page: MangaPage,
        config: ImageUpscalerConfig,
        isEnabled: Bool,
        filterConfig: ImageFilterConfig
    ) {
        primeFromMemoryCacheIfAvailable(
            page: page,
            config: config,
            isEnabled: isEnabled,
            filterConfig: filterConfig
        )
    }

    @discardableResult
    func primeFromMemoryCacheIfAvailable(
        page: MangaPage,
        config: ImageUpscalerConfig,
        isEnabled: Bool,
        filterConfig: ImageFilterConfig
    ) -> Bool {
        if let knownSize = OnlineImageLoader.shared.cachedImageSize(for: page.imageURL),
           knownSize.width > 0, knownSize.height > 0 {
            let ratio = knownSize.height / knownSize.width
            if ratio.isFinite, ratio > 0 {
                self.lastMeasuredAspectRatio = ratio
                self.lastMeasuredURL = page.imageURL
            }
        }

        guard let memOriginal = OnlineImageLoader.shared.cachedMemoryImage(for: page.imageURL) else {
            return false
        }

        recordAspectRatioIfValid(from: memOriginal, for: page.imageURL)
        self.currentLoadedURL = page.imageURL
        let targetFilterSig = filterConfig.cacheSignature
        let origSize = Self.pixelSize(of: memOriginal)

        if !isEnabled {
            let filterKey = ImageFilterPipeline.cacheKey(
                pageURL: page.imageURL,
                upscalerConfig: nil,
                isUpscaled: false
            )
            let fastDisplay = filterConfig.hasActiveFilters
                ? ImageFilterPipeline.shared.cachedImage(cacheKey: filterKey, config: filterConfig)
                : memOriginal
            guard let fastDisplay else { return false }

            self.originalImage = memOriginal
            self.processed = ProcessedPageImage(
                image: memOriginal,
                originalSize: origSize,
                outputSize: origSize,
                elapsedMs: 0,
                appliedModel: nil
            )
            self.lastIsEnabled = false
            self.lastAppliedConfig = nil
            self.lastAppliedFilterSignature = targetFilterSig
            self.errorMessage = nil
            self.isLoading = false
            self.badgeState.isUpscaling = false
            self.badgeState.progress = ""
            self.displayImage = fastDisplay
            return true
        }

        if let memUpscaled = PageUpscalerPipeline.shared.cachedImage(
            pageKey: page.imageURL,
            config: config
        ) {
            let filterKey = ImageFilterPipeline.cacheKey(
                pageURL: page.imageURL,
                upscalerConfig: config,
                isUpscaled: true
            )
            let fastDisplay = filterConfig.hasActiveFilters
                ? ImageFilterPipeline.shared.cachedImage(cacheKey: filterKey, config: filterConfig)
                : memUpscaled
            if let fastDisplay {
                self.originalImage = memOriginal
                self.processed = ProcessedPageImage(
                    image: memUpscaled,
                    originalSize: origSize,
                    outputSize: Self.pixelSize(of: memUpscaled),
                    elapsedMs: 0,
                    appliedModel: config.model,
                    notice: "命中缓存"
                )
                self.lastIsEnabled = true
                self.lastAppliedConfig = config
                self.lastAppliedFilterSignature = targetFilterSig
                self.errorMessage = nil
                self.isLoading = false
                self.badgeState.isUpscaling = false
                self.badgeState.progress = ""
                self.displayImage = fastDisplay
                return true
            }
        }

        let rawFilterKey = ImageFilterPipeline.cacheKey(
            pageURL: page.imageURL,
            upscalerConfig: nil,
            isUpscaled: false
        )
        let baselineDisplay = filterConfig.hasActiveFilters
            ? ImageFilterPipeline.shared.cachedImage(cacheKey: rawFilterKey, config: filterConfig)
            : memOriginal
        if let baselineDisplay {
            self.originalImage = memOriginal
            self.processed = nil
            self.lastIsEnabled = nil
            self.lastAppliedConfig = nil
            self.lastAppliedFilterSignature = nil
            self.errorMessage = nil
            self.isLoading = false
            self.badgeState.isUpscaling = false
            self.badgeState.progress = ""
            self.displayImage = baselineDisplay
        }
        return false
    }

    func markVisible() {
        isCurrentlyVisible = true
        pendingReleaseTask?.cancel()
        pendingReleaseTask = nil
    }

    /// 延迟释放离开视口的大图内存：避免 LazyVStack 边缘 1px 弹性抖动触发 onDisappear <-> .task 死循环
    func scheduleMemoryRelease(delayNanoseconds: UInt64 = 650_000_000) {
        isCurrentlyVisible = false
        pendingReleaseTask?.cancel()
        pendingReleaseTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, !self.isCurrentlyVisible else { return }
            self.pendingReleaseTask = nil
            self.releaseMemoryPreservingState()
        }
    }

    private func recordAspectRatioIfValid(from image: UIImage, for url: String) {
        guard image.size.width > 0, image.size.height > 0 else { return }
        let ratio = image.size.height / image.size.width
        if ratio.isFinite, ratio > 0 {
            lastMeasuredAspectRatio = ratio
            lastMeasuredURL = url
        }
    }

    func loadAndProcess(
        page: MangaPage,
        config: ImageUpscalerConfig,
        isEnabled: Bool,
        transitionAfterUpscaled: Bool,
        filterConfig: ImageFilterConfig = ImageFilterConfig.defaultConfig(),
        deferRealtimeUpscaleUntilScrollCalm: Bool = false
    ) async {
        pendingReleaseTask?.cancel()
        pendingReleaseTask = nil
        isActivelyLoading = true
        defer { isActivelyLoading = false }
        errorMessage = nil

        let targetFilterSig = filterConfig.cacheSignature

        // 若当前 Slot 被复用于不同页面或不同章节 URL，彻底重置旧图像与状态，坚决防止复用上一话旧图
        if lastMeasuredURL != page.imageURL {
            lastMeasuredAspectRatio = nil
            lastMeasuredURL = nil
        }
        if currentLoadedURL != page.imageURL {
            originalImage = nil
            processed = nil
            displayImage = nil
            lastAppliedConfig = nil
            lastIsEnabled = nil
            lastAppliedFilterSignature = nil
            badgeState.isUpscaling = false
            badgeState.progress = ""
            currentLoadedURL = page.imageURL
        }

        // 动态调滤镜极速响应快路径：原图已在内存，且超分配置/开启状态未变，仅调整滤镜参数时优先命中缓存，未命中异步执行 CoreImage 滤镜
        if let existingOriginal = originalImage {
            if !isEnabled {
                if lastIsEnabled == false {
                    if lastAppliedFilterSignature == targetFilterSig, displayImage != nil {
                        return
                    }
                    let filterKey = ImageFilterPipeline.cacheKey(
                        pageURL: page.imageURL,
                        upscalerConfig: nil,
                        isUpscaled: false
                    )
                    let finalImage: UIImage
                    if !filterConfig.hasActiveFilters {
                        finalImage = existingOriginal
                    } else if let cached = ImageFilterPipeline.shared.cachedImage(cacheKey: filterKey, config: filterConfig) {
                        finalImage = cached
                    } else {
                        finalImage = await ImageFilterPipeline.shared.processAsync(
                            image: existingOriginal,
                            cacheKey: filterKey,
                            config: filterConfig
                        )
                        guard !Task.isCancelled, currentLoadedURL == page.imageURL else { return }
                    }
                    self.lastAppliedFilterSignature = targetFilterSig
                    self.displayImage = finalImage
                    self.isLoading = false
                    return
                }
            } else if lastIsEnabled == true, lastAppliedConfig == config, let existingProcessed = processed {
                if lastAppliedFilterSignature == targetFilterSig, displayImage != nil {
                    return
                }
                let filterKey = ImageFilterPipeline.cacheKey(
                    pageURL: page.imageURL,
                    upscalerConfig: config,
                    isUpscaled: existingProcessed.appliedModel != nil
                )
                let finalImage: UIImage
                if !filterConfig.hasActiveFilters {
                    finalImage = existingProcessed.image
                } else if let cached = ImageFilterPipeline.shared.cachedImage(cacheKey: filterKey, config: filterConfig) {
                    finalImage = cached
                } else {
                    finalImage = await ImageFilterPipeline.shared.processAsync(
                        image: existingProcessed.image,
                        cacheKey: filterKey,
                        config: filterConfig
                    )
                    guard !Task.isCancelled, currentLoadedURL == page.imageURL else { return }
                }
                self.lastAppliedFilterSignature = targetFilterSig
                self.displayImage = finalImage
                self.isLoading = false
                return
            }
        }

        // 零闪烁内存全命中快路径：预载入已备齐原图 + 目标超分/滤镜时同步直出
        if let memOriginal = originalImage ?? OnlineImageLoader.shared.cachedMemoryImage(for: page.imageURL) {
            let origSize = Self.pixelSize(of: memOriginal)
            if !isEnabled {
                let filterKey = ImageFilterPipeline.cacheKey(
                    pageURL: page.imageURL,
                    upscalerConfig: nil,
                    isUpscaled: false
                )
                let fastDisplay = filterConfig.hasActiveFilters
                    ? ImageFilterPipeline.shared.cachedImage(cacheKey: filterKey, config: filterConfig)
                    : memOriginal
                if let fastDisplay {
                    loadGeneration &+= 1
                    recordAspectRatioIfValid(from: memOriginal, for: page.imageURL)
                    self.originalImage = memOriginal
                    self.processed = ProcessedPageImage(
                        image: memOriginal,
                        originalSize: origSize,
                        outputSize: origSize,
                        elapsedMs: 0,
                        appliedModel: nil
                    )
                    self.lastIsEnabled = false
                    self.lastAppliedConfig = nil
                    self.lastAppliedFilterSignature = targetFilterSig
                    self.isLoading = false
                    self.badgeState.isUpscaling = false
                    self.badgeState.progress = ""
                    self.displayImage = fastDisplay
                    return
                }
            } else if let memUpscaled = PageUpscalerPipeline.shared.cachedImage(
                pageKey: page.imageURL,
                config: config
            ) {
                let filterKey = ImageFilterPipeline.cacheKey(
                    pageURL: page.imageURL,
                    upscalerConfig: config,
                    isUpscaled: true
                )
                let fastDisplay = filterConfig.hasActiveFilters
                    ? ImageFilterPipeline.shared.cachedImage(cacheKey: filterKey, config: filterConfig)
                    : memUpscaled
                if let fastDisplay {
                    loadGeneration &+= 1
                    recordAspectRatioIfValid(from: memOriginal, for: page.imageURL)
                    self.originalImage = memOriginal
                    self.processed = ProcessedPageImage(
                        image: memUpscaled,
                        originalSize: origSize,
                        outputSize: Self.pixelSize(of: memUpscaled),
                        elapsedMs: 0,
                        appliedModel: config.model,
                        notice: "命中缓存"
                    )
                    self.lastIsEnabled = true
                    self.lastAppliedConfig = config
                    self.lastAppliedFilterSignature = targetFilterSig
                    self.isLoading = false
                    self.badgeState.isUpscaling = false
                    self.badgeState.progress = ""
                    self.displayImage = fastDisplay
                    return
                }
            }
        }

        loadGeneration &+= 1
        let currentGeneration = loadGeneration

        var rawLoadedImage: UIImage? = originalImage
        if rawLoadedImage == nil {
            if let memOriginal = OnlineImageLoader.shared.cachedMemoryImage(for: page.imageURL) {
                rawLoadedImage = memOriginal
            } else {
                isLoading = true
                do {
                    let img = try await OnlineImageLoader.shared.loadImage(
                        urlString: page.imageURL,
                        headers: page.headers
                    )
                    guard !Task.isCancelled, loadGeneration == currentGeneration else { return }
                    rawLoadedImage = img
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, loadGeneration == currentGeneration else { return }
                    errorMessage = error.localizedDescription
                    isLoading = false
                    return
                }
            }
        }

        guard let original = rawLoadedImage else { return }
        recordAspectRatioIfValid(from: original, for: page.imageURL)
        self.originalImage = original

        // 【原子化滤镜门禁】：先根据当前滤镜配置异步生成 1x 基准底图，绝不在屏幕上提前暴露未处理的原图，也绝不阻塞主线程
        let rawFilterKey = ImageFilterPipeline.cacheKey(
            pageURL: page.imageURL,
            upscalerConfig: nil,
            isUpscaled: false
        )
        let baselineFilteredImage: UIImage
        if !filterConfig.hasActiveFilters {
            baselineFilteredImage = original
        } else if let cachedRaw = ImageFilterPipeline.shared.cachedImage(cacheKey: rawFilterKey, config: filterConfig) {
            baselineFilteredImage = cachedRaw
        } else {
            baselineFilteredImage = await ImageFilterPipeline.shared.processAsync(
                image: original,
                cacheKey: rawFilterKey,
                config: filterConfig
            )
            guard !Task.isCancelled, loadGeneration == currentGeneration else { return }
        }

        // 若超分未启用，直接呈现带滤镜的原图，首帧即是最终效果，绝无二次跳变闪烁
        guard isEnabled else {
            let size = Self.pixelSize(of: original)
            processed = ProcessedPageImage(
                image: original,
                originalSize: size,
                outputSize: size,
                elapsedMs: 0,
                appliedModel: nil
            )
            lastIsEnabled = false
            lastAppliedConfig = nil
            self.lastAppliedFilterSignature = targetFilterSig
            self.displayImage = baselineFilteredImage
            self.isLoading = false
            return
        }

        // 超分已启用：秒显底图直接展示带滤镜的 baselineFilteredImage，基准色调从第 0 毫秒起就与最终成品完全一致
        self.displayImage = baselineFilteredImage
        self.isLoading = false

        let hasCachedUpscaled = PageUpscalerPipeline.shared.hasCachedResult(
            pageKey: page.imageURL,
            config: config
        )

        // 视口驻留防抖：未命中超分缓存的页面，若用户正在高速拖动/滑过，先等待停稳确认再抢锁超分；
        // 若途中用户继续滑走导致 Task 取消，直接退出不浪费计算与显存带宽
        if deferRealtimeUpscaleUntilScrollCalm && !hasCachedUpscaled && ReaderScrollActivityGate.shared.isActivelyScrolling {
            await ReaderScrollActivityGate.shared.waitUntilCalm(maxWaitNanoseconds: 650_000_000)
            guard !Task.isCancelled, loadGeneration == currentGeneration else { return }
        }

        if !hasCachedUpscaled {
            badgeState.isUpscaling = true
            badgeState.progress = ""
        }
        defer {
            if loadGeneration == currentGeneration {
                badgeState.isUpscaling = false
                badgeState.progress = ""
            }
        }
        let result = await PageUpscalerPipeline.shared.process(
            image: original,
            pageKey: page.imageURL,
            config: config,
            isEnabled: isEnabled,
            progress: { [weak self] pct in
                Task { @MainActor [weak self] in
                    guard let self, self.loadGeneration == currentGeneration else { return }
                    if self.badgeState.progress != pct {
                        self.badgeState.progress = pct
                    }
                }
            }
        )
        guard !Task.isCancelled, loadGeneration == currentGeneration else { return }
        self.processed = result
        if result.appliedModel != nil || result.notice != nil {
            self.lastIsEnabled = true
            self.lastAppliedConfig = config
        }

        let finalImage: UIImage
        if filterConfig.hasActiveFilters {
            let filterKey = ImageFilterPipeline.cacheKey(
                pageURL: page.imageURL,
                upscalerConfig: config,
                isUpscaled: result.appliedModel != nil
            )
            if let cached = ImageFilterPipeline.shared.cachedImage(cacheKey: filterKey, config: filterConfig) {
                finalImage = cached
            } else {
                finalImage = await ImageFilterPipeline.shared.processAsync(
                    image: result.image,
                    cacheKey: filterKey,
                    config: filterConfig
                )
                guard !Task.isCancelled, loadGeneration == currentGeneration else { return }
            }
        } else {
            finalImage = result.image
        }
        self.lastAppliedFilterSignature = targetFilterSig

        if loadGeneration == currentGeneration {
            badgeState.isUpscaling = false
            badgeState.progress = ""
        }

        // 滚动避让换图：现场算出的 2x/4x 巨幅超清图若恰好产出在用户滑动帧中，先等滚动减速停稳再无感替换，彻底消灭换图顿挫
        if deferRealtimeUpscaleUntilScrollCalm,
           result.appliedModel != nil,
           result.notice != "命中缓存",
           result.elapsedMs > 0,
           ReaderScrollActivityGate.shared.isActivelyScrolling {
            await ReaderScrollActivityGate.shared.waitUntilCalm(maxWaitNanoseconds: 1_500_000_000)
            guard !Task.isCancelled, loadGeneration == currentGeneration else { return }
        }

        // 条漫长列表中禁止用 withAnimation 包裹 displayImage 替换，防止隐式动画扩散至 LazyVStack 容器高度导致触底重排
        self.displayImage = finalImage
    }

    private static func pixelSize(of image: UIImage) -> CGSize {
        if let cg = image.cgImage {
            switch image.imageOrientation {
            case .left, .leftMirrored, .right, .rightMirrored:
                return CGSize(width: cg.height, height: cg.width)
            default:
                return CGSize(width: cg.width, height: cg.height)
            }
        }
        return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    /// 释放大图内存，防止 LazyVStack 长列表堆积爆内存（保留 lastMeasuredAspectRatio 防止占位高度回弹坍缩）
    func releaseMemoryPreservingState() {
        pendingReleaseTask?.cancel()
        pendingReleaseTask = nil
        loadGeneration &+= 1
        badgeState.isUpscaling = false
        badgeState.progress = ""
        originalImage = nil
        processed = nil
        displayImage = nil
        lastAppliedConfig = nil
        lastIsEnabled = nil
        lastAppliedFilterSignature = nil
        currentLoadedURL = nil
    }
}

/// 沉浸式在线漫画阅读器（支持条漫/翻页、实时切换 Waifu2x & Anime4K、左右分屏对比）
public struct ReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore

    let manga: Manga
    let chapters: [MangaChapter]
    private let initialChapterID: String

    @State private var currentChapter: MangaChapter
    @State private var pages: [MangaPage] = []
    @State private var currentPageIndex = 0
    @State private var initialSpecifiedPageIndex: Int?
    @State private var initialSpecifiedPageOffsetRatio: Double?
    @State private var pendingRestoreOffsetRatio: Double? = nil
    @State private var pendingRestoreAnchorPageIndex: Int? = nil
    @State private var isInitialResumeSession = false
    @State private var isRestoringInitialPage = false
    @State private var isSyncingPageIndexFromRestore = false
    @State private var isMaskingWebtoonRestore = false
    @State private var requestedScrollIndex: Int? = nil
    @State private var requestedScrollOffsetRatio: Double? = nil
    @State private var resumePositionToastText: String? = nil
    @State private var resumeToastDismissTask: Task<Void, Never>? = nil
    @State private var isLoadingChapter = true
    @State private var chapterError: String?

    @State private var showChrome = false
    @State private var showUpscalerSheet = false
    @State private var showTranslationSettingsSheet = false
    @ObservedObject private var translationManager = MangaTranslationManager.shared
    @State private var showConfigPreviewSheet = false
    @State private var showBackgroundPickerSheet = false
    @State private var showImageFilterSheet = false
    @State private var isCompareMode = false
    @StateObject private var hudStatus = ReaderHUDStatusBox()
    @State private var capturedPreviewImage: UIImage?
    @State private var previewImageHolder = PreviewImageHolder()
    @State private var dimensionWarmupTask: Task<Void, Never>? = nil
    @State private var activeLayoutMode: ReaderLayoutMode = .verticalWebtoon
    @State private var hasInitializedLayout = false
    @StateObject private var preloader = ReaderPreloadCoordinator()
    @StateObject private var pageCacheSnapshot = ReaderPageCacheSnapshotStore()
    @ObservedObject private var thumbnailStore = ReaderThumbnailStore.shared

    // 进度条预览交互与原点回溯状态
    @State private var isScrubbingProgress = false
    @State private var isActivelyDraggingScrubber = false
    @State private var scrubFraction: Double = 0
    @State private var activeScrubSpeed: ReaderScrubSpeed = .fast
    @State private var scrubSessionOriginIndex = 0
    @State private var scrubSessionOriginOffsetRatio: Double? = nil
    @State private var returnAnchorPageIndex: Int? = nil
    @State private var returnAnchorOffsetRatio: Double? = nil
    @State private var anchorJumpDestinationIndex: Int? = nil
    @State private var isProgrammaticJumping = false
    @State private var programmaticJumpToken = UUID()
    @State private var externalJumpNonce = 0
    @State private var cachedPageAspectRatios: [String: CGFloat] = [:]
    @State private var webtoonAspectCache = WebtoonAspectRatioCache()
    @State private var webtoonTracker = WebtoonViewportTracker()
    @State private var lastPersistedWebtoonBucket: String = ""
    @State private var progressPersistDebounceTask: Task<Void, Never>? = nil
    @State private var isWebtoonZoomed = false

    public init(
        manga: Manga,
        chapters: [MangaChapter],
        initialChapter: MangaChapter,
        initialPageIndex: Int? = nil,
        initialPageOffsetRatio: Double? = nil
    ) {
        self.manga = manga
        self.chapters = chapters
        self.initialChapterID = initialChapter.id
        _currentChapter = State(initialValue: initialChapter)
        _currentPageIndex = State(initialValue: initialPageIndex ?? 0)
        _initialSpecifiedPageIndex = State(initialValue: initialPageIndex)
        _initialSpecifiedPageOffsetRatio = State(initialValue: initialPageOffsetRatio)
    }

    private var currentChapterArrayIndex: Int? {
        chapters.firstIndex(where: { $0.id == currentChapter.id })
    }

    private var preloadSettingsSignature: String {
        "\(store.readerPreloadMode.rawValue)::\(store.enableImageUpscaler)::\(store.enableUpscalerPreload)::\(store.upscalerConfig.reloadKey)::\(store.upscalerConfig.remotePC.preloadAheadCount)::\(store.imageFilterConfig.cacheSignature)::\(store.preloadNextChapter)"
    }

    public var body: some View {
        GeometryReader { windowGeo in
            ZStack {
                // 右向左跟手拖拽退出容器（漫画内容与纸纹背景整体左移，右侧露出圆形进度环与红叉指示器）
                ReaderSwipeBackContainer(
                    isEnabled: store.enableEdgeSwipeDismiss,
                    isBlocked: isScrubbingProgress || isCompareMode,
                    allowFullScreenPan: activeLayoutMode == .verticalWebtoon && !isWebtoonZoomed && !showChrome,
                    readerBackground: store.preferredReaderBackground,
                    onDismiss: {
                        dismiss()
                    }
                ) {
                    ZStack {
                        readerBackgroundView
                            .frame(width: windowGeo.size.width, height: windowGeo.size.height)
                            .clipped()

                        if isLoadingChapter {
                            VStack(spacing: 12) {
                                ProgressView()
                                    .tint(.white)
                                Text("正在加载章节页面...")
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                            .frame(width: windowGeo.size.width, height: windowGeo.size.height)
                        } else if let chapterError {
                            VStack(spacing: 12) {
                                Image(systemName: "exclamationmark.triangle")
                                    .font(.largeTitle)
                                    .foregroundStyle(.orange)
                                Text(chapterError)
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.85))
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 24)
                                HStack {
                                    Button("返回") { dismiss() }
                                        .buttonStyle(.bordered)
                                    Button("重试") {
                                        Task { await loadChapterPages() }
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            }
                            .frame(width: windowGeo.size.width, height: windowGeo.size.height)
                        } else if pages.isEmpty {
                            VStack(spacing: 12) {
                                Image(systemName: "doc.questionmark")
                                    .font(.largeTitle)
                                    .foregroundStyle(.secondary)
                                Text("该章节暂无图片页")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 12) {
                                    Button("返回") { dismiss() }
                                        .buttonStyle(.bordered)
                                    Button("重试") {
                                        Task { await loadChapterPages() }
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            }
                            .frame(width: windowGeo.size.width, height: windowGeo.size.height)
                        } else {
                            readerContent(windowSize: windowGeo.size)
                                .id(currentChapter.id)
                                .frame(width: windowGeo.size.width, height: windowGeo.size.height)
                                .clipped()
                        }
                    }
                    .frame(width: windowGeo.size.width, height: windowGeo.size.height)
                    .clipped()
                }
                .zIndex(1)

                if isScrubbingProgress && pages.count > 1 && store.readerProgressStyle != .sideRail {
                    let insets = safeAreaInsetsResolved
                    ReaderScrubberPreviewOverlay(
                        pages: pages,
                        scrubFraction: scrubFraction,
                        originIndex: scrubSessionOriginIndex,
                        returnAnchorIndex: returnAnchorPageIndex,
                        isRightToLeft: activeLayoutMode == .pagedRTL,
                        upscalerConfig: store.upscalerConfig,
                        enableUpscaler: store.enableImageUpscaler,
                        bottomReservedHeight: insets.bottom + 108,
                        topSafeAreaInset: insets.top,
                        progressStyle: store.readerProgressStyle,
                        scrubSpeed: activeScrubSpeed,
                        isActivelyDragging: isActivelyDraggingScrubber,
                        onSelectFraction: { newFraction in
                            scrubFraction = newFraction
                            let focusIdx = min(max(Int(newFraction.rounded()), 0), max(pages.count - 1, 0))
                            thumbnailStore.scheduleHoverUpdate(pages: pages, focusIndex: focusIdx)
                        },
                        onConfirmJump: { targetIndex in
                            confirmScrubPreviewJump(to: targetIndex)
                        },
                        onDismissPreview: {
                            dismissScrubPreview()
                        },
                        thumbnailStore: thumbnailStore
                    )
                    .transition(.opacity)
                    .zIndex(11)
                }

                // 沉浸阅读态极简进度微轨 & 侧边隐形纵轨
                ReaderAmbientProgressOverlay(
                    style: store.readerProgressStyle,
                    showChrome: showChrome,
                    showAmbientProgress: store.showAmbientProgressInReader,
                    isScrubbing: isScrubbingProgress,
                    totalPages: pages.count,
                    currentPageIndex: currentPageIndex,
                    isRightToLeft: activeLayoutMode == .pagedRTL,
                    readerBackground: store.preferredReaderBackground,
                    safeAreaInsets: safeAreaInsetsResolved,
                    chapterTitle: currentChapter.title,
                    chapterIndex: currentChapterArrayIndex,
                    totalChapters: chapters.count,
                    onSideRailScrubBegin: { initialFraction in
                        captureScrubSessionOrigin()
                        scrubFraction = initialFraction
                        isScrubbingProgress = true
                    },
                    onSideRailScrubChanged: { newFraction in
                        scrubFraction = newFraction
                    },
                    onSideRailScrubEnd: { finalIndex in
                        isScrubbingProgress = false
                        commitProgressJump(
                            to: finalIndex,
                            targetOffsetRatio: nil,
                            originIndex: scrubSessionOriginIndex,
                            originOffsetRatio: scrubSessionOriginOffsetRatio,
                            recordAnchor: true
                        )
                    }
                )
                .zIndex(10)

                chromeOverlay
                    .zIndex(12)

                // 条漫精准续读定位完成轻提示胶囊（自动淡出，严格按物理安全区避让灵动岛与刘海）
                if let toastText = resumePositionToastText {
                    let resolvedInsets = safeAreaInsetsResolved
                    VStack {
                        HStack(spacing: 6) {
                            Image(systemName: "bookmark.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color(red: 0.96, green: 0.76, blue: 0.34))
                            Text(toastText)
                                .font(.system(size: 12.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.78), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                        )
                        .shadow(color: .black.opacity(0.28), radius: 8, y: 3)
                        .padding(.top, max(resolvedInsets.top, 20) + (showChrome ? 56 : 10))

                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .zIndex(14)
                }

                // 当处于对比模式且导航栏收起时，提供常驻半透明快捷退出按钮，彻底解决无法退出的死锁
                if isCompareMode {
                    let resolvedInsets = safeAreaInsetsResolved
                    VStack {
                        HStack {
                            Spacer()
                            Button {
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.92)) {
                                    isCompareMode = false
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "xmark")
                                        .font(.caption.bold())
                                    Text("退出对比")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .liquidGlassCapsule(interactive: true)
                            }
                            .padding(.trailing, max(resolvedInsets.right, 16))
                            .padding(.top, max(resolvedInsets.top, 20) + 8)
                        }
                        Spacer()
                    }
                    .opacity(showChrome ? 0 : 1)
                    .scaleEffect(showChrome ? 0.92 : 1.0)
                    .allowsHitTesting(!showChrome)
                    .animation(.spring(response: 0.30, dampingFraction: 0.92), value: showChrome)
                    .zIndex(13)
                }
            }
            .frame(width: windowGeo.size.width, height: windowGeo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .statusBarHidden(!showChrome)
        .onAppear {
            initializeLayoutIfNeeded()
            syncPreloaderSettings()
            store.beginReadingSession()
            ReaderDeviceInfoStore.shared.startMonitoring()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            persistCurrentReadingProgressImmediately()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            persistCurrentReadingProgressImmediately()
            store.endReadingSession()
            ReaderDeviceInfoStore.shared.stopMonitoring()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willTerminateNotification)) { _ in
            persistCurrentReadingProgressImmediately()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            store.beginReadingSession()
            ReaderDeviceInfoStore.shared.startMonitoring()
        }
        .task(id: currentChapter.id) {
            initializeLayoutIfNeeded()
            syncPreloaderSettings()
            await loadChapterPages()
        }
        .onDisappear {
            progressPersistDebounceTask?.cancel()
            progressPersistDebounceTask = nil
            dimensionWarmupTask?.cancel()
            dimensionWarmupTask = nil
            resumeToastDismissTask?.cancel()
            resumeToastDismissTask = nil
            preloader.cancelAll()
            thumbnailStore.cancelHoverPrefetch()
            ReaderScrollActivityGate.shared.reset()
            persistCurrentReadingProgressImmediately()
            store.endReadingSession()
            ReaderDeviceInfoStore.shared.stopMonitoring()
        }
        .onChange(of: currentPageIndex) { newIndex in
            if pages.indices.contains(newIndex),
               let cached = OnlineImageLoader.shared.cachedMemoryImage(for: pages[newIndex].imageURL) {
                recordPreviewImage(cached)
            }
            if let anchor = returnAnchorPageIndex {
                if newIndex == anchor && (activeLayoutMode != .verticalWebtoon || returnAnchorOffsetRatio == nil) {
                    returnAnchorPageIndex = nil
                    returnAnchorOffsetRatio = nil
                    anchorJumpDestinationIndex = nil
                } else if !isProgrammaticJumping,
                          let dest = anchorJumpDestinationIndex,
                          abs(newIndex - dest) > 5 {
                    returnAnchorPageIndex = nil
                    returnAnchorOffsetRatio = nil
                    anchorJumpDestinationIndex = nil
                }
            }
            preloader.updateCurrentPage(newIndex)
            if showChrome && (store.readerProgressStyle == .vernierDial || store.readerProgressStyle == .heatmapSeg) {
                refreshPageCacheSnapshot()
            }
            guard !isRestoringInitialPage, !isSyncingPageIndexFromRestore, !pages.isEmpty else { return }
            if activeLayoutMode != .verticalWebtoon || isCompareMode {
                scheduleProgressPersist(
                    pageIndex: newIndex,
                    pageOffsetRatio: nil,
                    isAtChapterBottom: nil
                )
            } else {
                scheduleWebtoonProgressPersistFromLatestSnapshot()
            }
            triggerAutoFollowTranslationIfNeeded(for: newIndex)
        }
        .onChange(of: preloadSettingsSignature) { _ in
            syncPreloaderSettings()
            refreshPageCacheSnapshot()
        }
        .onChange(of: showChrome) { isVisible in
            if isVisible {
                refreshPageCacheSnapshot()
            } else if isScrubbingProgress {
                dismissScrubPreview()
            }
        }
        .onChange(of: store.readerProgressStyle) { newStyle in
            if newStyle == .sideRail && isScrubbingProgress {
                dismissScrubPreview()
            }
            refreshPageCacheSnapshot()
        }
        .onChange(of: pages.count) { _ in
            refreshPageCacheSnapshot()
        }
        .onAppear {
            translationManager.beginReaderSession(for: manga.compositeKey)
        }
        .onDisappear {
            pageCacheSnapshot.cancel()
            let presentingInternalModal = showUpscalerSheet
                || showTranslationSettingsSheet
                || showConfigPreviewSheet
                || showBackgroundPickerSheet
                || showImageFilterSheet
            if !presentingInternalModal {
                translationManager.endReaderSession(for: manga.compositeKey)
            }
        }
        .sheet(isPresented: $showUpscalerSheet) {
            ReaderUpscalerSheet(
                manga: manga,
                config: $store.upscalerConfig,
                enableUpscaler: $store.enableImageUpscaler,
                transitionAfterUpscaled: $store.transitionAfterImageUpscaled,
                layoutMode: $activeLayoutMode,
                turningEffect: $store.pageTurningEffect,
                soundEnabled: $store.pageTurnSoundEnabled,
                showSpineShadow: $store.showSpineShadowInCurl,
                onOpenAdvancedConfig: {
                    let preview = resolveCurrentImageForPreview()
                    previewImageHolder.image = preview
                    capturedPreviewImage = preview
                    showUpscalerSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        showConfigPreviewSheet = true
                    }
                },
                onOpenImageFilter: {
                    let preview = resolveCurrentImageForPreview()
                    previewImageHolder.image = preview
                    capturedPreviewImage = preview
                    showUpscalerSheet = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        showImageFilterSheet = true
                    }
                }
            )
            .environmentObject(store)
            .readerLiquidGlassSheet(cornerRadius: 32)
        }
        .background {
            Color.clear
                .sheet(isPresented: $showTranslationSettingsSheet) {
                    TranslationSettingsView(embeddedInNavigation: false) {
                        showTranslationSettingsSheet = false
                    }
                }
        }
        .attachAppleTranslationBridge()
        .fullScreenCover(isPresented: $showConfigPreviewSheet) {
            let currentKey = pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].imageURL : nil
            ReaderImageUpscalerConfigView(
                imageForPreview: resolveCurrentImageForPreview(),
                pageKey: currentKey
            )
            .environmentObject(store)
        }
        .fullScreenCover(isPresented: $showImageFilterSheet) {
            ReaderImageFilterView(
                previewImage: resolveCurrentImageForPreview()
            )
            .environmentObject(store)
        }
        .sheet(isPresented: $showBackgroundPickerSheet) {
            ReaderBackgroundPickerSheet()
                .environmentObject(store)
                .readerLiquidGlassSheet(fractions: [0.68, 0.92], cornerRadius: 32)
        }
    }

    @ViewBuilder
    private var readerBackgroundView: some View {
        switch store.preferredReaderBackground {
        case .followSystem:
            Color(uiColor: .systemBackground).ignoresSafeArea()
        case .light:
            Color.white.ignoresSafeArea()
        case .dark:
            Color.black.ignoresSafeArea()
        case .immersive:
            immersiveBackdropView
                .ignoresSafeArea()
        case .texture:
            if store.readerTextureTarget == .imageOnly {
                imageOnlyBackdropView
                    .ignoresSafeArea()
            } else {
                ZStack {
                    paperTintBackdropView
                    PaperTextureOverlayView(
                        texture: store.readerTextureType,
                        opacity: store.readerTextureOpacity,
                        tintOpacity: store.readerTextureTintOpacity,
                        grainDensity: store.readerClassicGrainDensity
                    )
                }
                .compositingGroup()
                .ignoresSafeArea()
            }
        }
    }

    private var paperTintBackdropView: some View {
        ZStack {
            Color.white
            if store.readerTextureTintOpacity > 0.001 {
                store.readerTextureType.basePaperSwiftUIColor
                    .opacity(store.readerTextureTintOpacity)
            }
        }
    }

    private var usesImmersiveReaderBackdrop: Bool {
        store.preferredReaderBackground == .immersive
            || (store.preferredReaderBackground == .texture
                && store.readerTextureTarget == .imageOnly
                && store.readerImageOnlyBackdrop == .immersive)
    }

    private func recordPreviewImage(_ image: UIImage) {
        previewImageHolder.image = image
        if usesImmersiveReaderBackdrop {
            capturedPreviewImage = image
        }
    }

    private var immersiveBackdropView: some View {
        GeometryReader { geo in
            let bgImg = capturedPreviewImage
                ?? previewImageHolder.image
                ?? (pages.indices.contains(currentPageIndex)
                    ? OnlineImageLoader.shared.cachedImage(for: pages[currentPageIndex].imageURL)
                    : nil)
            ZStack {
                Color.black
                if let bgImg {
                    Image(uiImage: bgImg)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .blur(radius: 45)
                        .opacity(0.8)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
    }

    @ViewBuilder
    private var imageOnlyBackdropView: some View {
        switch store.readerImageOnlyBackdrop {
        case .paperTint:
            paperTintBackdropView
        case .followSystem:
            Color(uiColor: .systemBackground)
        case .light:
            Color.white
        case .dark:
            Color.black
        case .immersive:
            immersiveBackdropView
        }
    }

    private func isDoublePageActive(for windowSize: CGSize) -> Bool {
        store.enableLandscapeDoublePage
            && activeLayoutMode.isHorizontalPaged
            && !isCompareMode
            && windowSize.width > windowSize.height * 1.05
            && pages.count > 1
    }

    @ViewBuilder
    private func readerContent(windowSize: CGSize) -> some View {
        if activeLayoutMode == .verticalWebtoon && !isCompareMode {
            GeometryReader { geo in
                let contentWidth = geo.size.width

                ZoomableWebtoonContainer(
                    onSingleTap: {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.92)) {
                            showChrome.toggle()
                        }
                    },
                    onZoomStateChanged: { zoomed in
                        isWebtoonZoomed = zoomed
                    }
                ) {
                    ScrollViewReader { scrollProxy in
                        let showsSystemIndicator = store.readerProgressStyle != .sideRail
                        let webtoonSpacing = CGFloat(min(max(store.webtoonPageSpacing, 0), 80))
                        ScrollView(.vertical, showsIndicators: showsSystemIndicator) {
                            LazyVStack(spacing: webtoonSpacing) {
                                ForEach(pages) { page in
                                    VerticalMangaPageCell(
                                        page: page,
                                        allPages: pages,
                                        contentWidth: contentWidth,
                                        pageSpacing: webtoonSpacing,
                                        config: store.upscalerConfig,
                                        isEnabled: store.enableImageUpscaler,
                                        transitionAfterUpscaled: store.transitionAfterImageUpscaled,
                                        filterConfig: store.imageFilterConfig,
                                        background: store.preferredReaderBackground,
                                        texture: store.readerTextureType,
                                        textureOpacity: store.readerTextureOpacity,
                                        textureTintOpacity: store.readerTextureTintOpacity,
                                        textureGrainDensity: store.readerClassicGrainDensity,
                                        textureTarget: store.readerTextureTarget,
                                        imageOnlyBackdrop: store.readerImageOnlyBackdrop,
                                        textureReferenceSize: geo.size,
                                        aspectCache: webtoonAspectCache,
                                        viewportTracker: webtoonTracker,
                                        onStatusUpdate: { text in
                                            if page.index == currentPageIndex, hudStatus.text != text {
                                                hudStatus.text = text
                                            }
                                        },
                                        onImageLoaded: { img in
                                            webtoonAspectCache.record(pageID: page.id, imageSize: img.size)
                                            if page.index == currentPageIndex {
                                                recordPreviewImage(img)
                                            }
                                            checkAspectRatioIfUndetermined(with: img.size)
                                        },
                                        onPageReady: { readyIdx in
                                            if pages.indices.contains(readyIdx) {
                                                preloader.markPageReady(pageID: pages[readyIdx].id, index: readyIdx)
                                            }
                                        }
                                    )
                                    .equatable()
                                    .id(page.index)
                                }
                            }
                        }
                        .ignoresSafeArea()
                        .opacity(isMaskingWebtoonRestore ? 0.001 : 1.0)
                        .background(WebtoonScrollIndicatorSyncView(showsIndicator: showsSystemIndicator))
                        .id("webtoon_scroll_\(currentChapter.id)")
                        .onAppear {
                            configureWebtoonViewportTracker()
                            let targetPage = pendingRestoreAnchorPageIndex ?? currentPageIndex
                            let targetRatio = pendingRestoreOffsetRatio ?? 0.0
                            if isRestoringInitialPage || targetPage > 0 || targetRatio > 0.005 {
                                restoreWebtoonInitialPosition(proxy: scrollProxy)
                            } else {
                                isRestoringInitialPage = false
                                isMaskingWebtoonRestore = false
                            }
                        }
                        .onChange(of: pages.count) { newCount in
                            webtoonTracker.totalPages = newCount
                        }
                        .onChange(of: requestedScrollIndex) { target in
                            if let target = target {
                                let offsetToApply = requestedScrollOffsetRatio
                                requestedScrollIndex = nil
                                requestedScrollOffsetRatio = nil
                                scrollProxy.scrollTo(target, anchor: .top)
                                if let ratio = offsetToApply, ratio > 0.005 {
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 45_000_000)
                                        _ = webtoonTracker.applySubPageOffset(pageIndex: target, offsetRatio: ratio)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else if isDoublePageActive(for: windowSize) {
            // 横屏 / iPad 双页对开模式（支持封面偏移校正、自带宽图独占与对称书脊阴影）
            let spreads = ReaderSpreadBuilder.buildSpreads(
                pages: pages,
                isolateCover: store.isolateCoverInDoublePage,
                aspectRatios: cachedPageAspectRatios
            )
            DoublePageSpreadReaderView(
                spreads: spreads,
                upscalerConfig: store.upscalerConfig,
                enableUpscaler: store.enableImageUpscaler,
                transitionAfterUpscaled: store.transitionAfterImageUpscaled,
                filterConfig: store.imageFilterConfig,
                isRightToLeft: activeLayoutMode == .pagedRTL,
                turningEffect: store.pageTurningEffect,
                soundEnabled: store.pageTurnSoundEnabled,
                showSpineShadow: store.showSpineShadowInCurl,
                showDividingLine: store.showSpineDividingLine,
                background: store.preferredReaderBackground,
                texture: store.readerTextureType,
                textureOpacity: store.readerTextureOpacity,
                textureTintOpacity: store.readerTextureTintOpacity,
                textureGrainDensity: store.readerClassicGrainDensity,
                textureTarget: store.readerTextureTarget,
                imageOnlyBackdrop: store.readerImageOnlyBackdrop,
                currentPageIndex: $currentPageIndex,
                externalJumpNonce: externalJumpNonce,
                onSingleTap: {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.92)) {
                        showChrome.toggle()
                    }
                },
                onTapLocation: { normalizedPoint, isZoomed in
                    handlePageTap(
                        normalizedPoint: normalizedPoint,
                        isZoomed: isZoomed,
                        activeSpreads: spreads
                    )
                },
                onStatusUpdate: { text in
                    hudStatus.text = text
                },
                onImageLoaded: { loadedPage, img in
                    if img.size.width > 0, img.size.height > 0 {
                        let aspect = img.size.height / img.size.width
                        if cachedPageAspectRatios[loadedPage.id] == nil {
                            cachedPageAspectRatios[loadedPage.id] = aspect
                        }
                    }
                    if loadedPage.index == currentPageIndex {
                        recordPreviewImage(img)
                    }
                    checkAspectRatioIfUndetermined(with: img.size)
                },
                onPageReady: { readyIdx in
                    if pages.indices.contains(readyIdx) {
                        preloader.markPageReady(pageID: pages[readyIdx].id, index: readyIdx)
                    }
                }
            )
        } else if store.pageTurningEffect == .curling {
            // 仿真书本卷页模式 (PageCurl 3D立体网格折叠，支持水平/垂直卷页)
            StablePageCurlReaderView(
                pages: pages,
                upscalerConfig: store.upscalerConfig,
                enableUpscaler: store.enableImageUpscaler,
                transitionAfterUpscaled: store.transitionAfterImageUpscaled,
                filterConfig: store.imageFilterConfig,
                isCompareMode: isCompareMode,
                isRightToLeft: activeLayoutMode == .pagedRTL,
                isVertical: activeLayoutMode.isVerticalPaged,
                soundEnabled: store.pageTurnSoundEnabled,
                showSpineShadow: store.showSpineShadowInCurl,
                background: store.preferredReaderBackground,
                texture: store.readerTextureType,
                textureOpacity: store.readerTextureOpacity,
                textureTintOpacity: store.readerTextureTintOpacity,
                textureGrainDensity: store.readerClassicGrainDensity,
                textureTarget: store.readerTextureTarget,
                imageOnlyBackdrop: store.readerImageOnlyBackdrop,
                showDividingLine: store.showSpineDividingLine,
                currentPageIndex: $currentPageIndex,
                externalJumpNonce: externalJumpNonce,
                onSingleTap: {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.92)) {
                        showChrome.toggle()
                    }
                },
                onTapLocation: { normalizedPoint, isZoomed in
                    handlePageTap(normalizedPoint: normalizedPoint, isZoomed: isZoomed)
                },
                onStatusUpdate: { text in
                    hudStatus.text = text
                },
                onImageLoaded: { img in
                    recordPreviewImage(img)
                    checkAspectRatioIfUndetermined(with: img.size)
                },
                onPageReady: { readyIdx in
                    if pages.indices.contains(readyIdx) {
                        preloader.markPageReady(pageID: pages[readyIdx].id, index: readyIdx)
                    }
                }
            )
            .id("curl_\(activeLayoutMode.isVerticalPaged)")
        } else if store.pageTurningEffect == .cover {
            // 层叠覆盖模式 (Cover 纸页平移抽离与边缘落影，支持水平/垂直抽离)
            CoverPageReaderView(
                pages: pages,
                upscalerConfig: store.upscalerConfig,
                enableUpscaler: store.enableImageUpscaler,
                transitionAfterUpscaled: store.transitionAfterImageUpscaled,
                filterConfig: store.imageFilterConfig,
                isCompareMode: isCompareMode,
                isRightToLeft: activeLayoutMode == .pagedRTL,
                isVertical: activeLayoutMode.isVerticalPaged,
                soundEnabled: store.pageTurnSoundEnabled,
                background: store.preferredReaderBackground,
                texture: store.readerTextureType,
                textureOpacity: store.readerTextureOpacity,
                textureTintOpacity: store.readerTextureTintOpacity,
                textureGrainDensity: store.readerClassicGrainDensity,
                textureTarget: store.readerTextureTarget,
                imageOnlyBackdrop: store.readerImageOnlyBackdrop,
                showDividingLine: store.showSpineDividingLine,
                currentPageIndex: $currentPageIndex,
                externalJumpNonce: externalJumpNonce,
                onSingleTap: {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.92)) {
                        showChrome.toggle()
                    }
                },
                onTapLocation: { normalizedPoint, isZoomed in
                    handlePageTap(normalizedPoint: normalizedPoint, isZoomed: isZoomed)
                },
                onStatusUpdate: { text in
                    hudStatus.text = text
                },
                onImageLoaded: { img in
                    recordPreviewImage(img)
                    checkAspectRatioIfUndetermined(with: img.size)
                },
                onPageReady: { readyIdx in
                    if pages.indices.contains(readyIdx) {
                        preloader.markPageReady(pageID: pages[readyIdx].id, index: readyIdx)
                    }
                }
            )
        } else {
            // 阻尼磁吸滑动 (SnapPage) 与 零延迟模式 (Instant)，支持水平/垂直整页翻页
            SnapPageReaderView(
                pages: pages,
                upscalerConfig: store.upscalerConfig,
                enableUpscaler: store.enableImageUpscaler,
                transitionAfterUpscaled: store.transitionAfterImageUpscaled,
                filterConfig: store.imageFilterConfig,
                isCompareMode: isCompareMode,
                isRightToLeft: activeLayoutMode == .pagedRTL,
                isVertical: activeLayoutMode.isVerticalPaged,
                turningEffect: store.pageTurningEffect,
                soundEnabled: store.pageTurnSoundEnabled,
                background: store.preferredReaderBackground,
                texture: store.readerTextureType,
                textureOpacity: store.readerTextureOpacity,
                textureTintOpacity: store.readerTextureTintOpacity,
                textureGrainDensity: store.readerClassicGrainDensity,
                textureTarget: store.readerTextureTarget,
                imageOnlyBackdrop: store.readerImageOnlyBackdrop,
                currentPageIndex: $currentPageIndex,
                externalJumpNonce: externalJumpNonce,
                onSingleTap: {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.92)) {
                        showChrome.toggle()
                    }
                },
                onTapLocation: { normalizedPoint, isZoomed in
                    handlePageTap(normalizedPoint: normalizedPoint, isZoomed: isZoomed)
                },
                onStatusUpdate: { text in
                    hudStatus.text = text
                },
                onImageLoaded: { img in
                    recordPreviewImage(img)
                    checkAspectRatioIfUndetermined(with: img.size)
                },
                onPageReady: { readyIdx in
                    if pages.indices.contains(readyIdx) {
                        preloader.markPageReady(pageID: pages[readyIdx].id, index: readyIdx)
                    }
                }
            )
        }
    }

    private var chromeOverlay: some View {
        let insets = safeAreaInsetsResolved
        return ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                // 顶部导航栏（拖动预览期间平滑隐退，聚焦微弧画廊）
                HStack(spacing: 12) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .liquidGlassCircle(interactive: true)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(currentChapter.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)

                            if chapters.count > 1, let chIdx = currentChapterArrayIndex {
                                Text("\(chIdx + 1)/\(chapters.count)话")
                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.92))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.18), in: Capsule())
                                    .fixedSize()
                            }
                        }
                        ReaderHUDSubtitleView(
                            box: hudStatus,
                            fallbackText: store.enableImageUpscaler ? store.upscalerConfig.summaryText : "原图显示"
                        )
                    }

                    Spacer()

                    CompatGlassEffectContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            readerTranslationMenuButton
                            readerProgressStyleMenuButton

                            Button {
                                if !store.enableImageUpscaler {
                                    hudStatus.text = "请先开启画质增强"
                                    showUpscalerSheet = true
                                } else {
                                    if !isCompareMode && activeLayoutMode == .verticalWebtoon {
                                        if let snap = webtoonTracker.captureImmediateSnapshot(totalPages: pages.count) {
                                            pendingRestoreAnchorPageIndex = snap.topAnchorPageIndex
                                            pendingRestoreOffsetRatio = snap.topPageOffsetRatio
                                        }
                                    }
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        isCompareMode.toggle()
                                    }
                                }
                            } label: {
                                Image(systemName: "rectangle.split.2x1")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 34, height: 34)
                                    .liquidGlassCircle(
                                        interactive: true,
                                        tint: isCompareMode ? Color.accentColor : nil
                                    )
                            }
                            .accessibilityLabel(isCompareMode ? "退出原图对比" : "原图对比")
                        }
                    }
                }
                .padding(.leading, max(insets.left, 16))
                .padding(.trailing, max(insets.right, 16))
                .padding(.top, insets.top + 8)
                .padding(.bottom, 14)
                .background(
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.88),
                            Color.black.opacity(0.70),
                            Color.black.opacity(0.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .offset(y: showChrome ? 0 : -(insets.top + 88))
                .opacity(showChrome && !isScrubbingProgress ? 1 : 0)
                .allowsHitTesting(showChrome && !isScrubbingProgress)

                Spacer()

                // 底部控制栏（拖动轨道常驻不销毁，防止触摸流中断）
                VStack(spacing: 12) {
                    if pages.count > 1 {
                        ReaderActiveProgressBar(
                            style: store.readerProgressStyle,
                            totalPages: pages.count,
                            currentPageIndex: currentPageIndex,
                            isScrubbing: isScrubbingProgress,
                            scrubFraction: scrubFraction,
                            isRightToLeft: activeLayoutMode == .pagedRTL,
                            originAnchorIndex: isScrubbingProgress
                                ? (returnAnchorPageIndex ?? scrubSessionOriginIndex)
                                : returnAnchorPageIndex,
                            cacheStatuses: pageCacheSnapshot,
                            chapterIndex: currentChapterArrayIndex,
                            totalChapters: chapters.count,
                            onScrubBegin: { initialFraction in
                                if !isScrubbingProgress {
                                    captureScrubSessionOrigin()
                                }
                                scrubFraction = initialFraction
                                activeScrubSpeed = .fast
                                isActivelyDraggingScrubber = true
                                withAnimation(.easeOut(duration: 0.16)) {
                                    isScrubbingProgress = true
                                }
                                let focusIdx = min(max(Int(initialFraction.rounded()), 0), max(pages.count - 1, 0))
                                thumbnailStore.scheduleHoverUpdate(pages: pages, focusIndex: focusIdx)
                            },
                            onScrubChanged: { newFraction in
                                scrubFraction = newFraction
                                let focusIdx = min(max(Int(newFraction.rounded()), 0), max(pages.count - 1, 0))
                                thumbnailStore.scheduleHoverUpdate(pages: pages, focusIndex: focusIdx)
                            },
                            onSpeedChanged: { speed in
                                activeScrubSpeed = speed
                            },
                            onScrubEnd: { finalIndex in
                                activeScrubSpeed = .fast
                                withAnimation(.interactiveSpring(response: 0.24, dampingFraction: 0.88)) {
                                    isActivelyDraggingScrubber = false
                                    scrubFraction = Double(finalIndex)
                                }
                                // 松手后卡片悬停供用户查看与挑选，保持当前页及邻页缩略图继续载入，等待点击图片再跳转
                                thumbnailStore.scheduleHoverUpdate(pages: pages, focusIndex: finalIndex)
                            },
                            onQuickReturnAnchor: { anchorIndex in
                                confirmScrubPreviewJump(to: anchorIndex)
                            }
                        )
                    }

                    HStack(spacing: 6) {
                        Button {
                            switchChapter(delta: -1)
                        } label: {
                            Label("上一话", systemImage: "backward.end")
                                .font(.caption)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .disabled((currentChapterArrayIndex ?? 0) <= 0)

                        Spacer(minLength: 4)

                        Button {
                            showBackgroundPickerSheet = true
                        } label: {
                            readerBottomPillSurface(fallbackFill: Color.white.opacity(0.2)) {
                                HStack(spacing: 5) {
                                    Image(systemName: store.preferredReaderBackground.systemIcon)
                                    Text(store.preferredReaderBackground == .texture ? store.readerTextureType.shortName : store.preferredReaderBackground.title)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.82)
                                }
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                            }
                        }

                        Spacer(minLength: 4)

                        Button {
                            showUpscalerSheet = true
                        } label: {
                            if store.enableImageUpscaler {
                                readerBottomPillSurface(
                                    tint: Color.accentColor,
                                    fallbackFill: Color.accentColor
                                ) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "sparkles")
                                        Text(store.upscalerConfig.model.displayName)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.82)
                                    }
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                }
                            } else {
                                readerBottomCircleSurface(fallbackFill: Color.white.opacity(0.2)) {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 16, weight: .semibold))
                                        .frame(width: 36, height: 36)
                                }
                            }
                        }
                        .accessibilityLabel(store.enableImageUpscaler ? "画质增强（\(store.upscalerConfig.model.displayName)）" : "画质增强")

                        Spacer(minLength: 4)

                        Button {
                            switchChapter(delta: 1)
                        } label: {
                            Label("下一话", systemImage: "forward.end")
                                .font(.caption)
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .disabled({
                            guard let idx = currentChapterArrayIndex else { return true }
                            return idx >= chapters.count - 1
                        }())
                    }
                    .foregroundStyle(.white)
                    .opacity(isScrubbingProgress ? 0 : 1)
                    .allowsHitTesting(!isScrubbingProgress)
                }
                .padding(.leading, max(insets.left, 18))
                .padding(.trailing, max(insets.right, 18))
                .padding(.top, 14)
                .padding(.bottom, insets.bottom + 10)
                .background(
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.0),
                            Color.black.opacity(0.70),
                            Color.black.opacity(0.88)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .opacity(isScrubbingProgress ? 0.35 : 1.0)
                )
                .offset(y: showChrome ? 0 : (insets.bottom + 148))
                .opacity(showChrome ? 1 : 0)
                .allowsHitTesting(showChrome)
            }
            .animation(.spring(response: 0.30, dampingFraction: 0.92), value: showChrome)

            // 跨页跳转后的返回原点锚点胶囊（独立叠放在进度条上方，完全不影响滑轨几何位置）
            if showChrome && !isScrubbingProgress,
               let anchor = returnAnchorPageIndex,
               anchor >= 0,
               anchor < pages.count,
               anchor != currentPageIndex {
                HStack {
                    Spacer()
                    ReaderReturnAnchorPill(
                        anchorPageIndex: anchor,
                        onReturn: {
                            let targetOffset = returnAnchorOffsetRatio
                            withAnimation(.easeOut(duration: 0.18)) {
                                commitProgressJump(
                                    to: anchor,
                                    targetOffsetRatio: targetOffset,
                                    originIndex: nil,
                                    originOffsetRatio: nil,
                                    recordAnchor: false
                                )
                            }
                        },
                        onDismiss: {
                            withAnimation(.easeOut(duration: 0.18)) {
                                returnAnchorPageIndex = nil
                                returnAnchorOffsetRatio = nil
                                anchorJumpDestinationIndex = nil
                            }
                        }
                    )
                }
                .padding(.trailing, max(insets.right, 16))
                .padding(.bottom, insets.bottom + (pages.count > 1 ? 104 : 66))
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
    }

    @ViewBuilder
    private func readerBottomPillSurface<Content: View>(
        tint: Color? = nil,
        fallbackFill: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if AppDesignStyle.usesLiquidGlass {
            content()
                .foregroundStyle(.white)
                .liquidGlassCapsule(interactive: true, tint: tint)
        } else {
            content()
                .background(fallbackFill, in: Capsule())
                .foregroundStyle(.white)
        }
    }

    @ViewBuilder
    private func readerBottomCircleSurface<Content: View>(
        fallbackFill: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if AppDesignStyle.usesLiquidGlass {
            content()
                .foregroundStyle(.white)
                .liquidGlassCircle(interactive: true)
        } else {
            content()
                .background(fallbackFill, in: Circle())
                .foregroundStyle(.white)
        }
    }

    /// 获取当前设备绝对可靠的安全区域边距（防止全屏沉浸/隐藏状态栏时系统 UIWindow 错误返回 0）
    private var safeAreaInsetsResolved: UIEdgeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first

        if let scene = activeScene {
            let validWindows = scene.windows.filter {
                $0.bounds.width > 0 && ($0.safeAreaInsets.top > 0 || $0.safeAreaInsets.bottom > 0)
            }
            if let window = validWindows.first(where: { $0.isKeyWindow }) ?? validWindows.first {
                var insets = window.safeAreaInsets
                let isPortrait = (scene.interfaceOrientation.isPortrait || window.bounds.height >= window.bounds.width)
                if isPortrait && insets.top < hardwareBaselineSafeAreaTop {
                    insets.top = hardwareBaselineSafeAreaTop
                }
                if isPortrait && insets.bottom < 34 && hardwareBaselineSafeAreaTop > 24 {
                    insets.bottom = 34
                }
                return insets
            }
        }

        // 终极硬件基线兜底（按屏幕物理特征）
        let screenBounds = UIScreen.main.bounds
        let isPortrait = screenBounds.height >= screenBounds.width
        if isPortrait {
            return UIEdgeInsets(top: hardwareBaselineSafeAreaTop, left: 0, bottom: hardwareBaselineSafeAreaBottom, right: 0)
        } else {
            return UIEdgeInsets(top: 0, left: hardwareBaselineSafeAreaTop, bottom: 21, right: hardwareBaselineSafeAreaTop)
        }
    }

    /// 基于物理屏幕尺寸的硬件基线顶部安全区（即使系统窗口返回 0 也能精准规避灵动岛与刘海）
    private var hardwareBaselineSafeAreaTop: CGFloat {
        if UIDevice.current.userInterfaceIdiom == .pad {
            return 24
        }
        let maxDimension = max(UIScreen.main.bounds.height, UIScreen.main.bounds.width)
        if maxDimension >= 852 {
            // 灵动岛机型 (iPhone 14 Pro ~ 16 Pro / 17 全系，16 Pro 起安全区达 62pt)
            return 62
        } else if maxDimension >= 812 {
            // 刘海屏机型 (iPhone X/XS/XR/11/12/13/14 标准版)
            return 47
        } else {
            // 经典无刘海机型
            return 24
        }
    }

    /// 基于物理屏幕尺寸的硬件基线底部安全区
    private var hardwareBaselineSafeAreaBottom: CGFloat {
        let maxDimension = max(UIScreen.main.bounds.height, UIScreen.main.bounds.width)
        return maxDimension >= 812 ? 34 : 12
    }

    private func initializeLayoutIfNeeded() {
        guard !hasInitializedLayout else { return }
        activeLayoutMode = store.layoutMode(for: manga)
        hasInitializedLayout = true
    }

    /// 整页翻页模式（日漫 / 常规 / 上下翻页 / 横屏双页）三段式点击热区处理：
    /// - 水平翻页：左侧 [0, 0.30) / 中间 [0.30, 0.70] 唤出工具栏 / 右侧 (0.70, 1.0]
    /// - 上下翻页：上方 [0, 0.30) / 中间 [0.30, 0.70] 唤出工具栏 / 下方 (0.70, 1.0]
    private func handlePageTap(
        normalizedPoint: CGPoint,
        isZoomed: Bool,
        activeSpreads: [ReaderPageSpread]? = nil
    ) {
        // 工具栏展开时，点击屏幕任意位置优先收起工具栏，避免误翻页
        if showChrome {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.92)) {
                showChrome = false
            }
            return
        }

        // 未启用点击翻页、处于放大态、对比态或仅单页时，退回普通单击唤出工具栏
        guard store.enableTapPageTurn,
              activeLayoutMode != .verticalWebtoon,
              !isCompareMode,
              !isZoomed,
              pages.count > 1 else {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.92)) {
                showChrome.toggle()
            }
            return
        }

        let isVerticalTap = activeLayoutMode.isVerticalPaged && (activeSpreads == nil)
        let axisCoord = isVerticalTap ? normalizedPoint.y : normalizedPoint.x
        let isLeadingZone = axisCoord < 0.30
        let isTrailingZone = axisCoord > 0.70
        guard isLeadingZone || isTrailingZone else {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.92)) {
                showChrome.toggle()
            }
            return
        }

        // 默认：日漫 (RTL) 左=下一页、右=上一页；常规 (LTR) 左=上一页、右=下一页；上下翻页 上=上一页、下=下一页
        // 开启翻转方向开关后语义互换
        let baseLeadingIsNext = (!isVerticalTap && activeLayoutMode == .pagedRTL)
        let effectiveLeadingIsNext = store.invertTapPageTurn ? !baseLeadingIsNext : baseLeadingIsNext
        let goNext = isLeadingZone ? effectiveLeadingIsNext : !effectiveLeadingIsNext

        let targetIndex: Int
        if let spreads = activeSpreads, !spreads.isEmpty {
            let currentSpreadIdx = ReaderSpreadBuilder.spreadIndex(containingPage: currentPageIndex, in: spreads)
            let targetSpreadIdx = currentSpreadIdx + (goNext ? 1 : -1)
            guard spreads.indices.contains(targetSpreadIdx) else {
                #if canImport(UIKit)
                let generator = UIImpactFeedbackGenerator(style: .rigid)
                generator.impactOccurred(intensity: 0.65)
                #endif
                hudStatus.text = goNext ? "已是本话最后一页" : "已是本话第 1 页"
                return
            }
            targetIndex = spreads[targetSpreadIdx].primaryPage.index
        } else {
            targetIndex = currentPageIndex + (goNext ? 1 : -1)
        }

        guard pages.indices.contains(targetIndex) else {
            #if canImport(UIKit)
            let generator = UIImpactFeedbackGenerator(style: .rigid)
            generator.impactOccurred(intensity: 0.65)
            #endif
            hudStatus.text = goNext ? "已是本话最后一页" : "已是本话第 1 页"
            return
        }

        // 仅更新 currentPageIndex（不递增 externalJumpNonce），驱动底层容器执行对应翻页动画与音效
        currentPageIndex = targetIndex
    }

    private var readerTranslationMenuButton: some View {
        let currentURL = pages.indices.contains(currentPageIndex) ? pages[currentPageIndex].imageURL : ""
        let isTranslatingCurrent = !currentURL.isEmpty && translationManager.isTranslating(currentURL)
        let hasCurrentTranslated = !currentURL.isEmpty && translationManager.hasResult(for: currentURL)
        let isActiveOverlay = translationManager.isOverlayVisible

        return Menu {
            if isActiveOverlay {
                Button {
                    translationManager.resetReaderSession()
                    hudStatus.text = "已切换为原图"
                } label: {
                    Label("显示原图（关闭译文）", systemImage: "eye.slash")
                }

                if !hasCurrentTranslated && !isTranslatingCurrent && !currentURL.isEmpty {
                    Button {
                        translateCurrentVisiblePages(forceRefresh: false)
                    } label: {
                        Label("翻译当前页", systemImage: "character.bubble")
                    }
                }
            } else {
                Button {
                    translateCurrentVisiblePages(forceRefresh: false)
                } label: {
                    Label(hasCurrentTranslated ? "显示译文" : "翻译当前页", systemImage: "character.bubble")
                }
            }

            Button {
                translationManager.config.autoFollowPages.toggle()
                if translationManager.config.autoFollowPages {
                    translationManager.isOverlayVisible = true
                    hudStatus.text = "已开启自动跟随翻页翻译"
                    triggerAutoFollowTranslationIfNeeded(for: currentPageIndex)
                } else {
                    hudStatus.text = "已关闭自动跟随翻页翻译"
                }
            } label: {
                Label(
                    translationManager.config.autoFollowPages ? "关闭自动跟随翻页" : "开启自动跟随翻页",
                    systemImage: translationManager.config.autoFollowPages ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath"
                )
            }

            if !currentURL.isEmpty {
                Button {
                    translateCurrentVisiblePages(forceRefresh: true)
                } label: {
                    Label("重新翻译当前页", systemImage: "arrow.clockwise")
                }
            }

            Divider()

            Button {
                DispatchQueue.main.async {
                    showTranslationSettingsSheet = true
                }
            } label: {
                Label("翻译设置（\(translationManager.config.activeEngineSummary)）", systemImage: "slider.horizontal.3")
            }
        } label: {
            ZStack {
                if isTranslatingCurrent {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(0.78)
                } else {
                    Image(systemName: isActiveOverlay ? "character.bubble.fill" : "character.bubble")
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .foregroundStyle(.white)
            .frame(width: 34, height: 34)
            .liquidGlassCircle(
                interactive: true,
                tint: isActiveOverlay ? Color.purple.opacity(0.85) : nil
            )
        }
        .accessibilityLabel("漫画翻译")
    }

    private func currentVisiblePagesForTranslation(at index: Int) -> [MangaPage] {
        guard pages.indices.contains(index) else { return [] }
        if activeLayoutMode != .verticalWebtoon && isDoublePageActive(for: UIScreen.main.bounds.size) {
            let spreads = ReaderSpreadBuilder.buildSpreads(
                pages: pages,
                isolateCover: store.isolateCoverInDoublePage,
                aspectRatios: cachedPageAspectRatios
            )
            let sIdx = ReaderSpreadBuilder.spreadIndex(containingPage: index, in: spreads)
            if spreads.indices.contains(sIdx) {
                let spread = spreads[sIdx]
                if let sec = spread.secondaryPage {
                    return [spread.primaryPage, sec]
                }
                return [spread.primaryPage]
            }
        }
        return [pages[index]]
    }

    private func translateCurrentVisiblePages(forceRefresh: Bool) {
        let targets = currentVisiblePagesForTranslation(at: currentPageIndex)
        guard !targets.isEmpty else { return }

        translationManager.isOverlayVisible = true
        let engineDesc = translationManager.config.activeEngineSummary
        hudStatus.text = "正在翻译（\(engineDesc)）..."

        Task {
            var totalBubbles = 0
            var usedEngine = engineDesc
            var lastError: String?

            for targetPage in targets {
                do {
                    let result = try await translationManager.translatePage(
                        page: targetPage,
                        forceRefresh: forceRefresh
                    )
                    totalBubbles += result.bubbles.count
                    usedEngine = result.engineLabel
                } catch {
                    lastError = error.localizedDescription
                }
            }

            if totalBubbles > 0 {
                hudStatus.text = "已翻译 \(totalBubbles) 处对白 · \(usedEngine)"
                if translationManager.config.autoFollowPages {
                    let nextIdx = (targets.last?.index ?? currentPageIndex) + 1
                    if pages.indices.contains(nextIdx) {
                        translationManager.prefetchTranslationIfNeeded(page: pages[nextIdx])
                    }
                }
            } else if let err = lastError {
                hudStatus.text = "翻译提示：\(err)"
            } else {
                hudStatus.text = "本页未识别到对白文字"
            }
        }
    }

    private func triggerAutoFollowTranslationIfNeeded(for index: Int) {
        guard translationManager.isOverlayVisible, translationManager.config.autoFollowPages else {
            return
        }
        let targets = currentVisiblePagesForTranslation(at: index)
        guard !targets.isEmpty else { return }

        let needsWork = targets.contains { !translationManager.hasResult(for: $0.imageURL) }
        if needsWork {
            translateCurrentVisiblePages(forceRefresh: false)
        } else {
            let nextIdx = (targets.last?.index ?? index) + 1
            if pages.indices.contains(nextIdx) {
                translationManager.prefetchTranslationIfNeeded(page: pages[nextIdx])
            }
        }
    }

    private var readerProgressStyleMenuButton: some View {
        Menu {
            Section("进度条交互风格") {
                ForEach(ReaderProgressStyle.allCases) { style in
                    Button {
                        guard store.readerProgressStyle != style else { return }
                        withAnimation(.easeInOut(duration: 0.2)) {
                            store.readerProgressStyle = style
                        }
                        hudStatus.text = "进度条：\(style.displayName)"
                    } label: {
                        Label {
                            Text(style.displayName)
                        } icon: {
                            Image(systemName: store.readerProgressStyle == style ? "checkmark" : style.iconName)
                        }
                    }
                }
            }

            Divider()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    store.showAmbientProgressInReader.toggle()
                }
                hudStatus.text = store.showAmbientProgressInReader
                    ? "已开启沉浸态极简进度"
                    : "已开启纯净全屏（隐藏进度）"
            } label: {
                Label(
                    store.showAmbientProgressInReader ? "隐藏控制栏时显示进度 ✓" : "隐藏控制栏时显示进度",
                    systemImage: store.showAmbientProgressInReader ? "eye" : "eye.slash"
                )
            }
        } label: {
            Image(systemName: store.readerProgressStyle.iconName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .liquidGlassCircle(interactive: true)
        }
        .accessibilityLabel("切换进度条风格与沉浸态显示，当前为\(store.readerProgressStyle.displayName)")
    }

    private func refreshPageCacheSnapshot() {
        pageCacheSnapshot.refresh(
            pages: pages,
            enableUpscaler: store.enableImageUpscaler,
            upscalerConfig: store.upscalerConfig
        )
    }

    private func checkAspectRatioIfUndetermined(with size: CGSize) {
        guard store.autoDetectMangaLayout, store.customLayoutMode(for: manga) == nil else { return }
        guard size.width > 0, size.height > 0 else { return }

        let ratio = size.height / size.width
        // 若为高瘦条漫长图（>= 1.85），持久化记为韩漫条漫使详情页与下次打开保持一致，并即时切换为条漫
        if ratio >= 1.85 {
            store.recordAutoDetectedCategory(.koreanWebtoon, for: manga)
            if activeLayoutMode != .verticalWebtoon {
                if pendingRestoreAnchorPageIndex == nil,
                   let saved = store.progress(for: manga),
                   saved.chapterID == currentChapter.id,
                   (!saved.isChapterFinished || chapters.last?.id == currentChapter.id) {
                    let resolvedIdx = min(max(0, saved.pageIndex), max(0, pages.count - 1))
                    let resolvedRatio = saved.pageOffsetRatio.map { min(max($0, 0.0), 1.0) }
                    if resolvedIdx > 0 || (resolvedRatio ?? 0) > 0.005 {
                        pendingRestoreAnchorPageIndex = resolvedIdx
                        pendingRestoreOffsetRatio = resolvedRatio
                        isRestoringInitialPage = true
                        isMaskingWebtoonRestore = true
                    }
                }
                withAnimation(.easeInOut(duration: 0.25)) {
                    activeLayoutMode = .verticalWebtoon
                }
            }
        }
    }

    private func configureWebtoonViewportTracker() {
        webtoonTracker.totalPages = pages.count
        webtoonTracker.onViewportChanged = { snapshot in
            guard !isRestoringInitialPage, !isProgrammaticJumping, !pages.isEmpty else { return }
            if pages.indices.contains(snapshot.focusPageIndex), currentPageIndex != snapshot.focusPageIndex {
                currentPageIndex = snapshot.focusPageIndex
            }
            // 同张超长图内部滚动每跨越约 1% 步进或触底状态改变时触发防抖落盘，消除大步进丢失的半屏误差
            let ratioBucket = Int((snapshot.topPageOffsetRatio * 100.0).rounded(.down))
            let bucketKey = "\(currentChapter.id)#\(snapshot.topAnchorPageIndex)#\(ratioBucket)#\(snapshot.isAtBottom ? 1 : 0)"
            if bucketKey != lastPersistedWebtoonBucket {
                lastPersistedWebtoonBucket = bucketKey
                scheduleProgressPersist(
                    pageIndex: snapshot.topAnchorPageIndex,
                    pageOffsetRatio: snapshot.topPageOffsetRatio,
                    isAtChapterBottom: snapshot.isAtBottom
                )
            }
        }
        webtoonTracker.onScrollSettled = {
            guard !isRestoringInitialPage, !isProgrammaticJumping, !pages.isEmpty else { return }
            scheduleWebtoonProgressPersistFromLatestSnapshot(forceExact: true)
        }
        webtoonTracker.onRestoreAnchorAligned = { alignedPageIndex, alignedRatio, alignedWithRealHeight in
            if alignedWithRealHeight,
               let snap = webtoonTracker.captureImmediateSnapshot(totalPages: pages.count),
               pages.indices.contains(snap.focusPageIndex),
               currentPageIndex != snap.focusPageIndex {
                isSyncingPageIndexFromRestore = true
                currentPageIndex = snap.focusPageIndex
                isSyncingPageIndexFromRestore = false
            }
            if isInitialResumeSession && alignedWithRealHeight {
                isInitialResumeSession = false
                presentResumePositionToastIfNeeded(pageIndex: alignedPageIndex, offsetRatio: alignedRatio)
            }
        }
    }

    private func captureScrubSessionOrigin() {
        if activeLayoutMode == .verticalWebtoon && !isCompareMode,
           let snap = webtoonTracker.captureImmediateSnapshot(totalPages: pages.count) {
            scrubSessionOriginIndex = snap.topAnchorPageIndex
            scrubSessionOriginOffsetRatio = snap.topPageOffsetRatio
        } else {
            scrubSessionOriginIndex = currentPageIndex
            scrubSessionOriginOffsetRatio = nil
        }
    }

    private func scheduleWebtoonProgressPersistFromLatestSnapshot(forceExact: Bool = false) {
        guard let snap = webtoonTracker.captureImmediateSnapshot(totalPages: pages.count) else {
            scheduleProgressPersist(
                pageIndex: currentPageIndex,
                pageOffsetRatio: pendingRestoreOffsetRatio,
                isAtChapterBottom: false
            )
            return
        }
        let ratioBucket = Int((snap.topPageOffsetRatio * 100.0).rounded(.down))
        let bucketKey = "\(currentChapter.id)#\(snap.topAnchorPageIndex)#\(ratioBucket)#\(snap.isAtBottom ? 1 : 0)"
        if !forceExact && bucketKey == lastPersistedWebtoonBucket {
            return
        }
        lastPersistedWebtoonBucket = bucketKey
        scheduleProgressPersist(
            pageIndex: snap.topAnchorPageIndex,
            pageOffsetRatio: snap.topPageOffsetRatio,
            isAtChapterBottom: snap.isAtBottom,
            delayNanoseconds: forceExact ? 180_000_000 : 450_000_000
        )
    }

    /// 退出、切话、退后台或杀进程瞬间同步落盘精确阅读进度（含防护：若尚未完成首屏恢复或用户未手动滑过则保留原锚点）
    private func persistCurrentReadingProgressImmediately() {
        guard !pages.isEmpty else { return }
        progressPersistDebounceTask?.cancel()
        progressPersistDebounceTask = nil

        if activeLayoutMode == .verticalWebtoon && !isCompareMode {
            if isRestoringInitialPage {
                let preservedIndex = min(max(pendingRestoreAnchorPageIndex ?? currentPageIndex, 0), pages.count - 1)
                let preservedRatio = pendingRestoreOffsetRatio ?? 0.0
                store.updateProgress(
                    manga: manga,
                    chapter: currentChapter,
                    pageIndex: preservedIndex,
                    totalPages: pages.count,
                    chapterIndex: currentChapterArrayIndex,
                    totalChapters: chapters.count,
                    pageOffsetRatio: preservedRatio,
                    isAtChapterBottom: preservedRatio >= 0.995,
                    flushImmediately: true
                )
                return
            }

            if let anchor = webtoonTracker.activeRestoreAnchor, !webtoonTracker.hasUserInteracted {
                let preservedIndex = min(max(anchor.pageIndex, 0), pages.count - 1)
                store.updateProgress(
                    manga: manga,
                    chapter: currentChapter,
                    pageIndex: preservedIndex,
                    totalPages: pages.count,
                    chapterIndex: currentChapterArrayIndex,
                    totalChapters: chapters.count,
                    pageOffsetRatio: anchor.offsetRatio,
                    isAtChapterBottom: anchor.offsetRatio >= 0.995,
                    flushImmediately: true
                )
                return
            }

            if let snap = webtoonTracker.captureImmediateSnapshot(totalPages: pages.count) {
                store.updateProgress(
                    manga: manga,
                    chapter: currentChapter,
                    pageIndex: snap.topAnchorPageIndex,
                    totalPages: pages.count,
                    chapterIndex: currentChapterArrayIndex,
                    totalChapters: chapters.count,
                    pageOffsetRatio: snap.topPageOffsetRatio,
                    isAtChapterBottom: snap.isAtBottom,
                    flushImmediately: true
                )
            } else {
                store.updateProgress(
                    manga: manga,
                    chapter: currentChapter,
                    pageIndex: currentPageIndex,
                    totalPages: pages.count,
                    chapterIndex: currentChapterArrayIndex,
                    totalChapters: chapters.count,
                    pageOffsetRatio: 0.0,
                    isAtChapterBottom: false,
                    flushImmediately: true
                )
            }
        } else {
            store.updateProgress(
                manga: manga,
                chapter: currentChapter,
                pageIndex: currentPageIndex,
                totalPages: pages.count,
                chapterIndex: currentChapterArrayIndex,
                totalChapters: chapters.count,
                pageOffsetRatio: nil,
                isAtChapterBottom: nil,
                flushImmediately: true
            )
        }
    }

    /// 进度落盘防抖：避免条漫滑动期间主线程高频同步编码与触发 AppStore 全树重绘
    private func scheduleProgressPersist(
        pageIndex: Int,
        pageOffsetRatio: Double?,
        isAtChapterBottom: Bool?,
        delayNanoseconds: UInt64 = 450_000_000
    ) {
        let chapterSnapshot = currentChapter
        let totalPagesSnapshot = pages.count
        let chapterIndexSnapshot = currentChapterArrayIndex
        let totalChaptersSnapshot = chapters.count

        progressPersistDebounceTask?.cancel()
        progressPersistDebounceTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled, currentChapter.id == chapterSnapshot.id else { return }
            store.updateProgress(
                manga: manga,
                chapter: chapterSnapshot,
                pageIndex: pageIndex,
                totalPages: totalPagesSnapshot,
                chapterIndex: chapterIndexSnapshot,
                totalChapters: totalChaptersSnapshot,
                pageOffsetRatio: pageOffsetRatio,
                isAtChapterBottom: isAtChapterBottom
            )
        }
    }

    private func switchChapter(delta: Int) {
        guard let currentIndex = currentChapterArrayIndex else { return }
        let targetIndex = currentIndex + delta
        guard chapters.indices.contains(targetIndex) else { return }
        let nextChapter = chapters[targetIndex]
        dimensionWarmupTask?.cancel()
        dimensionWarmupTask = nil
        resumeToastDismissTask?.cancel()
        resumeToastDismissTask = nil
        resumePositionToastText = nil
        thumbnailStore.cancelHoverPrefetch()
        persistCurrentReadingProgressImmediately()
        isScrubbingProgress = false
        isActivelyDraggingScrubber = false
        returnAnchorPageIndex = nil
        returnAnchorOffsetRatio = nil
        anchorJumpDestinationIndex = nil
        pendingRestoreOffsetRatio = nil
        pendingRestoreAnchorPageIndex = nil
        isInitialResumeSession = false
        isMaskingWebtoonRestore = false
        isProgrammaticJumping = false
        lastPersistedWebtoonBucket = ""
        cachedPageAspectRatios.removeAll()
        webtoonAspectCache.clear()
        webtoonTracker.resetForChapterChange()
        previewImageHolder.image = nil
        // 关键防御：切换章节时立即清空旧页面并置位加载状态，杜绝上一话内容在切换瞬间残留闪烁
        self.pages = []
        self.currentPageIndex = 0
        self.isLoadingChapter = true
        currentChapter = nextChapter
    }

    /// 取消进度条悬停预览卡片，保持留在当前阅读位置不跳转
    private func dismissScrubPreview() {
        thumbnailStore.cancelHoverPrefetch()
        activeScrubSpeed = .fast
        isActivelyDraggingScrubber = false
        withAnimation(.easeOut(duration: 0.18)) {
            isScrubbingProgress = false
        }
    }

    /// 确认从悬停预览卡片跳转到目标页（点击居中大图、居中扇面卡片或快捷回跳锚点时触发）
    private func confirmScrubPreviewJump(to targetIndex: Int) {
        thumbnailStore.cancelHoverPrefetch()
        activeScrubSpeed = .fast
        isActivelyDraggingScrubber = false
        withAnimation(.easeOut(duration: 0.18)) {
            isScrubbingProgress = false
        }
        let targetOffset: Double? = (targetIndex == returnAnchorPageIndex) ? returnAnchorOffsetRatio : nil
        commitProgressJump(
            to: targetIndex,
            targetOffsetRatio: targetOffset,
            originIndex: scrubSessionOriginIndex,
            originOffsetRatio: scrubSessionOriginOffsetRatio,
            recordAnchor: true
        )
    }

    /// 统一处理进度条松手跳转或回跳锚点定位，支持条漫长图页内精确偏移回跳
    private func commitProgressJump(
        to targetIndex: Int,
        targetOffsetRatio: Double?,
        originIndex: Int?,
        originOffsetRatio: Double?,
        recordAnchor: Bool
    ) {
        guard pages.indices.contains(targetIndex) else { return }
        webtoonTracker.clearRestoreAnchor()

        if targetIndex == returnAnchorPageIndex && (targetOffsetRatio != nil || returnAnchorOffsetRatio == nil) {
            returnAnchorPageIndex = nil
            returnAnchorOffsetRatio = nil
            anchorJumpDestinationIndex = nil
        } else if recordAnchor, let origin = originIndex, origin != targetIndex {
            if returnAnchorPageIndex == nil {
                returnAnchorPageIndex = origin
                returnAnchorOffsetRatio = originOffsetRatio
            }
            anchorJumpDestinationIndex = targetIndex
        }

        let needsSamePageOffsetJump = (targetIndex == currentPageIndex) && ((targetOffsetRatio ?? 0) > 0.005)
        guard targetIndex != currentPageIndex || needsSamePageOffsetJump else { return }

        let token = UUID()
        programmaticJumpToken = token
        isProgrammaticJumping = true
        webtoonTracker.isSuppressed = true
        externalJumpNonce &+= 1
        currentPageIndex = targetIndex

        if activeLayoutMode == .verticalWebtoon && !isCompareMode {
            requestedScrollOffsetRatio = targetOffsetRatio
            requestedScrollIndex = targetIndex
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 85_000_000)
                guard programmaticJumpToken == token else { return }
                requestedScrollOffsetRatio = targetOffsetRatio
                requestedScrollIndex = targetIndex

                try? await Task.sleep(nanoseconds: 200_000_000)
                guard programmaticJumpToken == token else { return }
                isProgrammaticJumping = false
                webtoonTracker.isSuppressed = false
                if let snap = webtoonTracker.captureImmediateSnapshot(totalPages: pages.count) {
                    if pages.indices.contains(snap.focusPageIndex), currentPageIndex != snap.focusPageIndex {
                        currentPageIndex = snap.focusPageIndex
                    }
                    scheduleWebtoonProgressPersistFromLatestSnapshot()
                }
            }
        } else {
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard programmaticJumpToken == token else { return }
                isProgrammaticJumping = false
                webtoonTracker.isSuppressed = false
            }
        }
    }

    private func syncPreloaderSettings() {
        preloader.updateSettings(
            preloadMode: store.readerPreloadMode,
            enableUpscaler: store.enableImageUpscaler,
            enableUpscalerPreload: store.enableUpscalerPreload,
            upscalerConfig: store.upscalerConfig,
            filterConfig: store.imageFilterConfig,
            preloadNextChapter: store.preloadNextChapter
        )
    }

    private func loadChapterPages() async {
        chapterError = nil

        let targetIndex: Int
        let targetOffsetRatio: Double?
        let isResumingSavedPosition: Bool

        if let specified = initialSpecifiedPageIndex, currentChapter.id == initialChapterID {
            targetIndex = specified
            if let specifiedRatio = initialSpecifiedPageOffsetRatio {
                targetOffsetRatio = specifiedRatio
            } else if let saved = store.progress(for: manga),
                      saved.chapterID == currentChapter.id,
                      saved.pageIndex == specified,
                      (!saved.isChapterFinished || chapters.last?.id == currentChapter.id) {
                targetOffsetRatio = saved.pageOffsetRatio
            } else {
                targetOffsetRatio = nil
            }
            isResumingSavedPosition = (targetIndex > 0) || ((targetOffsetRatio ?? 0) > 0.02)
            self.initialSpecifiedPageIndex = nil
            self.initialSpecifiedPageOffsetRatio = nil
        } else if let saved = store.progress(for: manga),
                  saved.chapterID == currentChapter.id,
                  (!saved.isChapterFinished || chapters.last?.id == currentChapter.id) {
            targetIndex = saved.pageIndex
            targetOffsetRatio = saved.pageOffsetRatio
            isResumingSavedPosition = (targetIndex > 0) || ((targetOffsetRatio ?? 0) > 0.02)
        } else {
            targetIndex = 0
            targetOffsetRatio = nil
            isResumingSavedPosition = false
        }

        // 优先命中永久离线缓存页面清单（断网/弱网下实现零网络等待秒开）
        if let offlinePages = OfflineDownloadManager.shared.offlinePages(
            mangaKey: manga.compositeKey,
            chapterID: currentChapter.id
        ), !offlinePages.isEmpty {
            applyLoadedChapterPages(
                offlinePages,
                targetIndex: targetIndex,
                targetOffsetRatio: targetOffsetRatio,
                isInitialResume: isResumingSavedPosition
            )
            isLoadingChapter = false
            return
        }

        // 若 L3 已预取本话页面列表，直接瞬时切入免去章节 Loading 等待
        if let prefetchedPages = preloader.consumePrefetchedPages(for: currentChapter.id), !prefetchedPages.isEmpty {
            applyLoadedChapterPages(
                prefetchedPages,
                targetIndex: targetIndex,
                targetOffsetRatio: targetOffsetRatio,
                isInitialResume: isResumingSavedPosition
            )
            isLoadingChapter = false
            return
        }

        isLoadingChapter = true

        guard let adapter = store.adapter(for: manga.sourceID) else {
            chapterError = "未找到图源适配器 [\(manga.sourceID)]"
            isLoadingChapter = false
            return
        }

        do {
            let loadedPages = try await adapter.fetchPages(for: currentChapter)
            applyLoadedChapterPages(
                loadedPages,
                targetIndex: targetIndex,
                targetOffsetRatio: targetOffsetRatio,
                isInitialResume: isResumingSavedPosition
            )
        } catch {
            self.chapterError = error.localizedDescription
        }

        isLoadingChapter = false
    }

    private func applyLoadedChapterPages(
        _ loadedPages: [MangaPage],
        targetIndex: Int,
        targetOffsetRatio: Double?,
        isInitialResume: Bool
    ) {
        progressPersistDebounceTask?.cancel()
        progressPersistDebounceTask = nil
        dimensionWarmupTask?.cancel()
        dimensionWarmupTask = nil
        self.pages = loadedPages
        self.isScrubbingProgress = false
        self.isActivelyDraggingScrubber = false
        self.returnAnchorPageIndex = nil
        self.returnAnchorOffsetRatio = nil
        self.anchorJumpDestinationIndex = nil
        self.isProgrammaticJumping = false
        self.lastPersistedWebtoonBucket = ""
        self.cachedPageAspectRatios.removeAll()
        self.webtoonAspectCache.clear()
        self.webtoonTracker.resetForChapterChange()
        self.webtoonTracker.totalPages = loadedPages.count
        self.previewImageHolder.image = nil

        let resolvedIndex = min(max(0, targetIndex), max(0, loadedPages.count - 1))
        let resolvedOffsetRatio: Double? = {
            guard let raw = targetOffsetRatio, raw.isFinite, raw > 0.001 else { return nil }
            return min(max(raw, 0.0), 1.0)
        }()
        let needsWebtoonRestore = (resolvedIndex > 0) || ((resolvedOffsetRatio ?? 0) > 0.005)

        self.currentPageIndex = resolvedIndex
        self.pendingRestoreAnchorPageIndex = needsWebtoonRestore ? resolvedIndex : nil
        self.pendingRestoreOffsetRatio = resolvedOffsetRatio
        self.isInitialResumeSession = isInitialResume && needsWebtoonRestore
        self.isRestoringInitialPage = needsWebtoonRestore
        self.isMaskingWebtoonRestore = needsWebtoonRestore && activeLayoutMode == .verticalWebtoon && !loadedPages.isEmpty

        if !loadedPages.isEmpty {
            // 首帧前先从持久尺寸索引批量装载整话已知高宽比（纯内存 O(1) 极速，消除冷启动前方页面假高度顶偏）；
            // 对目标页邻近缺失项再同步探测磁盘文件头宽高（< 1ms）
            for idx in 0..<loadedPages.count {
                _ = webtoonAspectCache.resolvedRatio(for: loadedPages[idx])
            }
            let warmStart = max(0, resolvedIndex - 2)
            let warmEnd = min(loadedPages.count - 1, resolvedIndex + 2)
            if warmStart <= warmEnd {
                let priorityURLs = (warmStart...warmEnd).map { loadedPages[$0].imageURL }
                OnlineImageLoader.shared.warmUpDiskCachedDimensions(for: priorityURLs)
                for idx in warmStart...warmEnd {
                    _ = webtoonAspectCache.resolvedRatio(for: loadedPages[idx])
                }
            }

            let pageURLs = loadedPages.map(\.imageURL)
            dimensionWarmupTask = Task.detached(priority: .utility) {
                OnlineImageLoader.shared.warmUpDiskCachedDimensions(for: pageURLs)
            }

            // 若即将恢复上次进度，暂不提前覆写磁盘中精确存档（特别是 isAtChapterBottom / 精确偏移）
            if !needsWebtoonRestore {
                let persistedOffsetForMode: Double? = (activeLayoutMode == .verticalWebtoon) ? 0.0 : nil
                let persistedAtBottom: Bool? = (activeLayoutMode == .verticalWebtoon) ? false : nil
                store.updateProgress(
                    manga: manga,
                    chapter: currentChapter,
                    pageIndex: resolvedIndex,
                    totalPages: loadedPages.count,
                    chapterIndex: currentChapterArrayIndex,
                    totalChapters: chapters.count,
                    pageOffsetRatio: persistedOffsetForMode,
                    isAtChapterBottom: persistedAtBottom
                )
            }
            let appStore = store
            syncPreloaderSettings()
            preloader.updateContext(
                chapterID: currentChapter.id,
                pages: loadedPages,
                chapters: chapters,
                currentChapterIndex: currentChapterArrayIndex,
                sourceID: manga.sourceID,
                initialPageIndex: resolvedIndex,
                adapterProvider: { [weak appStore] sourceID in
                    appStore?.adapter(for: sourceID)
                }
            )
            preloader.updateCurrentPage(resolvedIndex)
        }
    }

    /// 条漫模式状态驱动持续锚点恢复：先挂载目标页，再挂起持久锚点锁实时抵抗上方页面增高顶偏直至完全落稳
    private func restoreWebtoonInitialPosition(proxy: ScrollViewProxy) {
        let target = min(max(0, pendingRestoreAnchorPageIndex ?? currentPageIndex), max(0, pages.count - 1))
        let ratio = pendingRestoreOffsetRatio ?? 0.0
        guard target > 0 || ratio > 0.005 else {
            pendingRestoreAnchorPageIndex = nil
            pendingRestoreOffsetRatio = nil
            isInitialResumeSession = false
            isRestoringInitialPage = false
            isMaskingWebtoonRestore = false
            webtoonTracker.clearRestoreAnchor()
            webtoonTracker.isSuppressed = false
            return
        }

        let chapterIDSnapshot = currentChapter.id
        let shouldShowResumeToast = isInitialResumeSession
        webtoonTracker.isSuppressed = true
        webtoonTracker.prepareForRestore()
        webtoonTracker.armRestoreAnchor(pageIndex: target, offsetRatio: ratio)

        Task { @MainActor in
            if target > 0 {
                proxy.scrollTo(target, anchor: .top)
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
            guard currentChapter.id == chapterIDSnapshot else { return }

            if target > 0 && !webtoonTracker.hasUserInteracted {
                proxy.scrollTo(target, anchor: .top)
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard currentChapter.id == chapterIDSnapshot else { return }

            let targetHasRealHeight: Bool = {
                guard pages.indices.contains(target) else { return false }
                return webtoonAspectCache.resolvedRatio(for: pages[target]) != nil
            }()

            if !webtoonTracker.hasUserInteracted {
                _ = webtoonTracker.applySubPageOffset(pageIndex: target, offsetRatio: ratio)
            }

            // 注意：此处仅解除首屏等待与黑幕遮罩，并不清除 webtoonTracker.activeRestoreAnchor！
            // 后续目标页真实高度落稳或上方前序页异步加载变高时，锚点锁会继续实时将其重钉回准确位置
            pendingRestoreAnchorPageIndex = nil
            pendingRestoreOffsetRatio = nil
            isRestoringInitialPage = false
            webtoonTracker.isSuppressed = false

            withAnimation(.easeOut(duration: 0.15)) {
                isMaskingWebtoonRestore = false
            }

            if targetHasRealHeight {
                if let snap = webtoonTracker.captureImmediateSnapshot(totalPages: pages.count),
                   pages.indices.contains(snap.focusPageIndex),
                   currentPageIndex != snap.focusPageIndex {
                    isSyncingPageIndexFromRestore = true
                    currentPageIndex = snap.focusPageIndex
                    isSyncingPageIndexFromRestore = false
                }
                if isInitialResumeSession && shouldShowResumeToast {
                    isInitialResumeSession = false
                    presentResumePositionToastIfNeeded(pageIndex: target, offsetRatio: ratio)
                }
            }
        }
    }

    private func presentResumePositionToastIfNeeded(pageIndex: Int, offsetRatio: Double) {
        guard !pages.isEmpty, (pageIndex > 0 || offsetRatio > 0.02) else { return }
        let total = max(1, pages.count)
        let pct: Int
        if pageIndex >= total - 1 && offsetRatio >= 0.995 {
            pct = 100
        } else {
            pct = min(99, max(1, Int((((Double(pageIndex) + min(max(offsetRatio, 0), 0.99)) / Double(total)) * 100.0).rounded())))
        }
        let label = "已续读至上次位置 · \(pct)%"

        resumeToastDismissTask?.cancel()
        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
            resumePositionToastText = label
        }
        resumeToastDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_450_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                resumePositionToastText = nil
            }
        }
    }

    /// 解析用于超分高级预览的图片（最高优先读取当前页原始缓存原图，避免已超分/预热邻居图污染，确保对比基准 100% 真实）
    private func resolveCurrentImageForPreview() -> UIImage {
        if pages.indices.contains(currentPageIndex) {
            let page = pages[currentPageIndex]
            if let cached = OnlineImageLoader.shared.cachedImage(for: page.imageURL), cached.size.width > 0 {
                return cached
            }
        }
        if let holderImg = previewImageHolder.image, holderImg.size.width > 0 {
            return holderImg
        }
        if let captured = capturedPreviewImage, captured.size.width > 0 {
            return captured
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
        return UIImage()
    }
}

private struct VerticalMangaPageCell: View, Equatable {
    static func == (lhs: VerticalMangaPageCell, rhs: VerticalMangaPageCell) -> Bool {
        lhs.page == rhs.page
            && lhs.allPages.count == rhs.allPages.count
            && lhs.contentWidth == rhs.contentWidth
            && lhs.pageSpacing == rhs.pageSpacing
            && lhs.config == rhs.config
            && lhs.isEnabled == rhs.isEnabled
            && lhs.transitionAfterUpscaled == rhs.transitionAfterUpscaled
            && lhs.filterConfig == rhs.filterConfig
            && lhs.background == rhs.background
            && lhs.texture == rhs.texture
            && lhs.textureOpacity == rhs.textureOpacity
            && lhs.textureTintOpacity == rhs.textureTintOpacity
            && lhs.textureGrainDensity == rhs.textureGrainDensity
            && lhs.textureTarget == rhs.textureTarget
            && lhs.imageOnlyBackdrop == rhs.imageOnlyBackdrop
            && lhs.textureReferenceSize == rhs.textureReferenceSize
    }

    let page: MangaPage
    let allPages: [MangaPage]
    let contentWidth: CGFloat
    let pageSpacing: CGFloat
    let config: ImageUpscalerConfig
    let isEnabled: Bool
    let transitionAfterUpscaled: Bool
    let filterConfig: ImageFilterConfig
    let background: ReaderBackground
    let texture: ReaderTextureType
    let textureOpacity: Double
    let textureTintOpacity: Double
    let textureGrainDensity: Double
    let textureTarget: ReaderTextureTarget
    let imageOnlyBackdrop: ReaderImageOnlyBackdrop
    let textureReferenceSize: CGSize?
    let aspectCache: WebtoonAspectRatioCache
    let viewportTracker: WebtoonViewportTracker
    let onStatusUpdate: (String) -> Void
    var onImageLoaded: ((UIImage) -> Void)?
    var onPageReady: ((Int) -> Void)?

    @StateObject private var slot: ReaderPageSlot
    @ObservedObject private var translationManager = MangaTranslationManager.shared

    init(
        page: MangaPage,
        allPages: [MangaPage],
        contentWidth: CGFloat,
        pageSpacing: CGFloat = 0,
        config: ImageUpscalerConfig,
        isEnabled: Bool,
        transitionAfterUpscaled: Bool,
        filterConfig: ImageFilterConfig = ImageFilterConfig.defaultConfig(),
        background: ReaderBackground = .followSystem,
        texture: ReaderTextureType = .classic,
        textureOpacity: Double = 0.4,
        textureTintOpacity: Double = 1.0,
        textureGrainDensity: Double = 1.0,
        textureTarget: ReaderTextureTarget = .both,
        imageOnlyBackdrop: ReaderImageOnlyBackdrop = .paperTint,
        textureReferenceSize: CGSize? = nil,
        aspectCache: WebtoonAspectRatioCache,
        viewportTracker: WebtoonViewportTracker,
        onStatusUpdate: @escaping (String) -> Void,
        onImageLoaded: ((UIImage) -> Void)? = nil,
        onPageReady: ((Int) -> Void)? = nil
    ) {
        self.page = page
        self.allPages = allPages
        self.contentWidth = contentWidth
        self.pageSpacing = pageSpacing
        self.config = config
        self.isEnabled = isEnabled
        self.transitionAfterUpscaled = transitionAfterUpscaled
        self.filterConfig = filterConfig
        self.background = background
        self.texture = texture
        self.textureOpacity = textureOpacity
        self.textureTintOpacity = textureTintOpacity
        self.textureGrainDensity = textureGrainDensity
        self.textureTarget = textureTarget
        self.imageOnlyBackdrop = imageOnlyBackdrop
        self.textureReferenceSize = textureReferenceSize
        self.aspectCache = aspectCache
        self.viewportTracker = viewportTracker
        self.onStatusUpdate = onStatusUpdate
        self.onImageLoaded = onImageLoaded
        self.onPageReady = onPageReady
        _slot = StateObject(
            wrappedValue: ReaderPageSlot(
                page: page,
                config: config,
                isEnabled: isEnabled,
                filterConfig: filterConfig
            )
        )
    }

    private var resolvedPlaceholderHeight: CGFloat {
        let scale = UIScreen.main.scale
        if contentWidth > 0, let ratio = slot.lastMeasuredAspectRatio ?? aspectCache.resolvedRatio(for: page), ratio > 0 {
            return WebtoonAspectRatioCache.alignedHeight(
                contentWidth: contentWidth,
                aspectRatio: ratio,
                scale: scale
            )
        }
        // 未实测页面使用更贴近漫画常规高度的占位值，减少底部多页同时挤入视口造成剧烈高度暴涨
        guard contentWidth > 0 else { return 480 }
        return max(480, ceil(contentWidth * 1.35))
    }

    private var shouldApplyImageTexture: Bool {
        background == .texture && (textureTarget == .both || textureTarget == .imageOnly)
    }

    private var shouldApplyPlaceholderTexture: Bool {
        background == .texture && (textureTarget == .both || textureTarget == .backgroundOnly)
    }

    /// 沉浸模式且页间存在上下缝隙时，按可达原版 ShadowableView 参数为页面本体添加柔和上下投影；0 pt 无缝拼接时关闭以防接缝黑线
    private var shouldApplyImmersiveShadow: Bool {
        background == .immersive && pageSpacing > 0 && slot.displayImage != nil
    }

    private var expectedAnchorHeight: CGFloat? {
        guard contentWidth > 0 else { return nil }
        let scale = UIScreen.main.scale
        if let displayImage = slot.displayImage, displayImage.size.width > 0 {
            let lockedAspect = slot.lastMeasuredAspectRatio
                ?? aspectCache.resolvedRatio(for: page)
                ?? (displayImage.size.height / displayImage.size.width)
            return WebtoonAspectRatioCache.alignedHeight(
                contentWidth: contentWidth,
                aspectRatio: lockedAspect,
                scale: scale
            )
        }
        if slot.errorMessage != nil {
            return 260
        }
        if let ratio = slot.lastMeasuredAspectRatio ?? aspectCache.resolvedRatio(for: page), ratio > 0 {
            return WebtoonAspectRatioCache.alignedHeight(
                contentWidth: contentWidth,
                aspectRatio: ratio,
                scale: scale
            )
        }
        return nil
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if let displayImage = slot.displayImage {
                if contentWidth > 0, displayImage.size.width > 0 {
                    let scale = UIScreen.main.scale
                    let pixelSize = 1.0 / scale
                    // 优先锁定原图首次确定的精确高宽比，确保 1x -> 2x 超分替换及翻译叠层时高度 0.0px 波动
                    let lockedAspect = slot.lastMeasuredAspectRatio
                        ?? aspectCache.resolvedRatio(for: page)
                        ?? (displayImage.size.height / displayImage.size.width)
                    let alignedHeight = WebtoonAspectRatioCache.alignedHeight(
                        contentWidth: contentWidth,
                        aspectRatio: lockedAspect,
                        scale: scale
                    )

                    // 透明漫画兜底白底，避免透出底层静态背景造成纹理重影
                    if shouldApplyImageTexture {
                        Color.white
                            .frame(width: contentWidth, height: alignedHeight)
                    }

                    // 核心抗接缝设计 (Subpixel Anti-Seam Overlap)：
                    // 图片高度增加 1 物理像素微重叠，并在显示上严格无缝衔接
                    let resolvedWebtoonImg = translationManager.resolvedDisplayImage(
                        for: page.imageURL,
                        baseImage: displayImage
                    )
                    Image(uiImage: resolvedWebtoonImg)
                        .resizable()
                        .scaledToFill()
                        .frame(width: contentWidth, height: alignedHeight + pixelSize)
                        .frame(width: contentWidth, height: alignedHeight, alignment: .top)
                        .clipped()

                    // 真实物理纸张原生底色正片叠底 (支持 0%~100% 着色浓度调节，0% 时保留原图纯白不发黄)
                    if shouldApplyImageTexture {
                        if textureTintOpacity > 0.001 {
                            texture.basePaperSwiftUIColor
                                .opacity(textureTintOpacity)
                                .blendMode(.multiply)
                                .frame(width: contentWidth, height: alignedHeight)
                                .clipped()
                        }

                        // 拟真纸质材质纹理正片叠底：使用纯数值确定性相位（零 GeometryReader，彻底杜绝触底重排死锁）
                        let pageOffsetY = aspectCache.cumulativeOffsetY(
                            beforePageIndex: page.index,
                            pages: allPages,
                            contentWidth: contentWidth,
                            scale: scale,
                            pageSpacing: pageSpacing
                        )
                        PaperTextureOverlayView(
                            texture: texture,
                            opacity: textureOpacity,
                            tintOpacity: textureTintOpacity,
                            grainDensity: textureGrainDensity,
                            phaseAnchor: .deterministicOffset(
                                width: contentWidth,
                                height: alignedHeight,
                                offsetY: pageOffsetY
                            ),
                            referenceSize: textureReferenceSize
                        )
                        .frame(width: contentWidth, height: alignedHeight)
                    }
                } else {
                    if shouldApplyImageTexture {
                        Color.white
                    }

                    let resolvedFallbackImg = translationManager.resolvedDisplayImage(
                        for: page.imageURL,
                        baseImage: displayImage
                    )
                    Image(uiImage: resolvedFallbackImg)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)

                    if shouldApplyImageTexture {
                        if textureTintOpacity > 0.001 {
                            texture.basePaperSwiftUIColor
                                .opacity(textureTintOpacity)
                                .blendMode(.multiply)
                        }

                        PaperTextureOverlayView(
                            texture: texture,
                            opacity: textureOpacity,
                            tintOpacity: textureTintOpacity,
                            grainDensity: textureGrainDensity,
                            phaseAnchor: .local,
                            referenceSize: textureReferenceSize
                        )
                    }
                }

                WebtoonUpscaleBadgeView(
                    state: slot.badgeState,
                    modelName: config.model.displayName
                )
            } else if let err = slot.errorMessage {
                ZStack {
                    if shouldApplyPlaceholderTexture {
                        Color.white
                        if textureTintOpacity > 0.001 {
                            texture.basePaperSwiftUIColor
                                .opacity(textureTintOpacity)
                        }
                        PaperTextureOverlayView(
                            texture: texture,
                            opacity: textureOpacity,
                            tintOpacity: textureTintOpacity,
                            grainDensity: textureGrainDensity,
                            phaseAnchor: .local,
                            referenceSize: textureReferenceSize
                        )
                    } else {
                        Color.white.opacity(0.06)
                    }

                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(textColorForBackground.opacity(0.8))
                        Button("重试") {
                            Task { await triggerLoad() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 260)
                .clipped()
            } else {
                ZStack {
                    if shouldApplyPlaceholderTexture {
                        Color.white
                        if textureTintOpacity > 0.001 {
                            texture.basePaperSwiftUIColor
                                .opacity(textureTintOpacity)
                        }
                        PaperTextureOverlayView(
                            texture: texture,
                            opacity: textureOpacity,
                            tintOpacity: textureTintOpacity,
                            grainDensity: textureGrainDensity,
                            phaseAnchor: .local,
                            referenceSize: textureReferenceSize
                        )
                    } else {
                        Color.white.opacity(0.05)
                    }

                    VStack(spacing: 10) {
                        ProgressView().tint(textColorForBackground)
                        Text("加载第 \(page.index + 1) 页...")
                            .font(.caption)
                            .foregroundStyle(textColorForBackground.opacity(0.75))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: resolvedPlaceholderHeight)
                .clipped()
            }
        }
        .shadow(
            color: shouldApplyImmersiveShadow ? Color.black.opacity(0.4) : .clear,
            radius: shouldApplyImmersiveShadow ? 4 : 0,
            x: 0,
            y: 0
        )
        .background(
            WebtoonPageAnchorRepresentable(
                pageIndex: page.index,
                hasResolvedImageRatio: slot.displayImage != nil
                    || slot.lastMeasuredAspectRatio != nil
                    || aspectCache.resolvedRatio(for: page) != nil,
                expectedHeight: expectedAnchorHeight,
                tracker: viewportTracker
            )
        )
        .task(id: "\(page.id)::\(config.reloadKey)::\(isEnabled)::\(filterConfig.cacheSignature)") {
            slot.markVisible()
            await triggerLoad()
        }
        .onAppear {
            slot.markVisible()
        }
        .onDisappear {
            slot.scheduleMemoryRelease()
        }
    }

    private var textColorForBackground: Color {
        switch background {
        case .light:
            return .black
        case .followSystem:
            return .primary
        case .texture:
            if textureTarget == .imageOnly {
                return imageOnlyBackdrop.placeholderTextColor
            }
            return Color(red: 0.2, green: 0.18, blue: 0.15)
        default:
            return .white
        }
    }

    private func triggerLoad() async {
        await slot.loadAndProcess(
            page: page,
            config: config,
            isEnabled: isEnabled,
            transitionAfterUpscaled: transitionAfterUpscaled,
            filterConfig: filterConfig,
            deferRealtimeUpscaleUntilScrollCalm: true
        )
        guard !Task.isCancelled else { return }
        if slot.errorMessage == nil, slot.displayImage != nil {
            onPageReady?(page.index)
        }
        if let orig = slot.originalImage {
            onImageLoaded?(orig)
        }
        if let p = slot.processed {
            let orig = "\(Int(p.originalSize.width))×\(Int(p.originalSize.height))"
            let out = "\(Int(p.outputSize.width))×\(Int(p.outputSize.height))"
            if let notice = p.notice {
                onStatusUpdate("\(orig) → \(out) · \(notice)")
            } else if let model = p.appliedModel {
                onStatusUpdate("\(model.displayName) · \(orig) → \(out) · \(p.elapsedMs)ms")
            } else {
                onStatusUpdate("原图 \(orig)")
            }
        }
    }
}

/// 阅读器底部弹出的实时超分 & 排版配置面板
private struct ReaderUpscalerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore

    let manga: Manga
    @Binding var config: ImageUpscalerConfig
    @Binding var enableUpscaler: Bool
    @Binding var transitionAfterUpscaled: Bool
    @Binding var layoutMode: ReaderLayoutMode
    @Binding var turningEffect: PageTurningEffect
    @Binding var soundEnabled: Bool
    @Binding var showSpineShadow: Bool
    var onOpenAdvancedConfig: () -> Void
    var onOpenImageFilter: () -> Void
    @ObservedObject private var flagshipModelStore = FlagshipUpscalerModelStore.shared
    @ObservedObject private var pcStore = RemotePCUpscalerStore.shared

    private var tapTurnDirectionSummary: String {
        if layoutMode.isVerticalPaged {
            return store.invertTapPageTurn ? "上→下一页 · 下→上一页" : "上→上一页 · 下→下一页"
        }
        let baseLeftIsNext = (layoutMode == .pagedRTL)
        let effectiveLeftIsNext = store.invertTapPageTurn ? !baseLeftIsNext : baseLeftIsNext
        return effectiveLeftIsNext ? "左→下一页 · 右→上一页" : "左→上一页 · 右→下一页"
    }

    private var expectedAnchorHeight: CGFloat? {
        guard contentWidth > 0 else { return nil }
        let scale = UIScreen.main.scale
        if let displayImage = slot.displayImage, displayImage.size.width > 0 {
            let lockedAspect = slot.lastMeasuredAspectRatio
                ?? aspectCache.resolvedRatio(for: page)
                ?? (displayImage.size.height / displayImage.size.width)
            return WebtoonAspectRatioCache.alignedHeight(
                contentWidth: contentWidth,
                aspectRatio: lockedAspect,
                scale: scale
            )
        }
        if slot.errorMessage != nil {
            return 260
        }
        if let ratio = slot.lastMeasuredAspectRatio ?? aspectCache.resolvedRatio(for: page), ratio > 0 {
            return WebtoonAspectRatioCache.alignedHeight(
                contentWidth: contentWidth,
                aspectRatio: ratio,
                scale: scale
            )
        }
        return nil
    }

    var body: some View {
        CompatNavigationContainer {
            Form {
                Section {
                    Button {
                        onOpenImageFilter()
                    } label: {
                        HStack {
                            Image(systemName: "camera.filters")
                                .foregroundStyle(Color.accentColor)
                            Text("画面滤镜")
                                .font(.body.weight(.medium))
                            Spacer()
                            if store.imageFilterConfig.hasActiveFilters {
                                Text("\(store.imageFilterConfig.activeFilterTypes.count) 项启用")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("未启用")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                } header: {
                    Text("画面色彩与线条调节")
                } footer: {
                    Text("支持将彩漫转黑白、改善扫描图发灰、锐化画面线条、调节色温护眼以及暗部层次微调。")
                }
                Section {
                    Picker("排版方式", selection: Binding(
                        get: { layoutMode },
                        set: { newMode in
                            layoutMode = newMode
                            store.setLayoutMode(newMode, for: manga)
                        }
                    )) {
                        ForEach(ReaderLayoutMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }

                    if store.customLayoutMode(for: manga) != nil {
                        HStack {
                            Label("已单独为此漫画指定排版", systemImage: "pin.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("恢复智能匹配") {
                                store.setLayoutMode(nil, for: manga)
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    layoutMode = store.layoutMode(for: manga)
                                }
                            }
                            .font(.caption.weight(.semibold))
                        }
                    } else if store.autoDetectMangaLayout {
                        let category = store.detectedCategory(for: manga)
                        HStack {
                            Label(
                                category == .koreanWebtoon
                                    ? "智能匹配：韩漫 (已自动切换条漫滚动)"
                                    : (category == .japaneseManga
                                        ? "智能匹配：日漫 (已自动切换日漫翻页)"
                                        : "常规模式 (使用默认排版)"),
                                systemImage: category == .normal ? "info.circle" : "sparkles"
                            )
                            .font(.caption)
                            .foregroundStyle(category == .normal ? Color.secondary : Color.accentColor)
                        }
                    }

                    if layoutMode == .verticalWebtoon {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text("页面上下间距")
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
                    } else {
                        Picker("翻页特效", selection: $turningEffect) {
                            ForEach(PageTurningEffect.allCases) { effect in
                                Text(effect.displayName).tag(effect)
                            }
                        }

                        if layoutMode.isHorizontalPaged {
                            Toggle("横屏 / iPad 双页对开", isOn: $store.enableLandscapeDoublePage)

                            if store.enableLandscapeDoublePage {
                                Toggle("封面单独成页（对开偏移校正）", isOn: $store.isolateCoverInDoublePage)
                            }
                        }

                        Toggle(layoutMode.isVerticalPaged ? "点击上下两侧翻页" : "点击左右两侧翻页", isOn: $store.enableTapPageTurn)

                        if store.enableTapPageTurn {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("点击翻页方向")
                                        .font(.body)
                                    Text(tapTurnDirectionSummary)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        store.invertTapPageTurn.toggle()
                                    }
                                    #if canImport(UIKit)
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    #endif
                                } label: {
                                    Label(
                                        "翻转方向",
                                        systemImage: layoutMode.isVerticalPaged ? "arrow.up.arrow.down" : "arrow.left.arrow.right"
                                    )
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                                        .foregroundStyle(Color.accentColor)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Toggle("翻页音效与轻触震动", isOn: $soundEnabled)

                        if turningEffect == .curling {
                            Toggle(
                                layoutMode.isVerticalPaged ? "仿真卷页顶部装订阴影" : "书脊中缝立体渐变阴影",
                                isOn: $showSpineShadow
                            )
                        }
                    }

                    Toggle("右向左滑动退出漫画", isOn: $store.enableEdgeSwipeDismiss)
                } header: {
                    Text("阅读排版与翻页动画")
                } footer: {
                    if store.autoDetectMangaLayout {
                        Text("系统已开启智能排版：韩漫自动采用条漫滚动，日漫自动采用从右向左翻页；手动切换后将仅为当前漫画记住选择。")
                    }
                }

                Section {
                    Toggle("启用 AI 画质增强", isOn: $enableUpscaler)
                    Toggle("增强后平滑淡入", isOn: $transitionAfterUpscaled)
                    if enableUpscaler && store.readerPreloadMode.isEnabled {
                        Toggle(
                            config.model == .remotePC ? "空闲预热超分（PC 接力）" : "空闲预热下一页超分",
                            isOn: $store.enableUpscalerPreload
                        )
                        if store.enableUpscalerPreload && config.model == .remotePC {
                            Stepper(
                                value: $config.remotePC.preloadAheadCount,
                                in: 1...8
                            ) {
                                HStack {
                                    Text("预超分页数")
                                    Spacer()
                                    Text("向后 \(config.remotePC.preloadAheadCount) 页")
                                        .font(.subheadline.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    Toggle("解除超分尺寸限制（慎用）", isOn: $config.bypassSizeLimit)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("超分引擎")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        UpscalerEngineSelectorBar(selection: $config.model)
                    }

                    if config.model == .flagshipCoreML {
                        if flagshipModelStore.installedOrderedList.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "icloud.and.arrow.down")
                                    .foregroundStyle(.orange)
                                Text("尚未下载旗舰模型，请点击下方进入模型商店获取")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Picker("旗舰 AI 模型", selection: $config.flagshipModelID) {
                                ForEach(flagshipModelStore.installedOrderedList) { rec in
                                    Text("\(rec.descriptor.shortName) (\(rec.descriptor.scale)x)")
                                        .tag(rec.descriptor.id)
                                }
                            }
                        }
                    } else if config.model == .remotePC {
                        if pcStore.models.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "desktopcomputer")
                                    .foregroundStyle(.green)
                                Text(pcStore.endpoint.isConfigured ? "请点击下方刷新电脑端模型库" : "请点击下方设置电脑 IP 或从 WebDAV 一键导入")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Picker("电脑端模型", selection: $config.remotePC.modelID) {
                                Text("自动选择首个模型").tag("")
                                ForEach(pcStore.models) { item in
                                    Text("\(item.name) (\(item.scale)x)")
                                        .tag(item.id)
                                }
                            }
                        }

                        Picker("输出放大倍率", selection: $config.remotePC.outputScaleMode) {
                            ForEach(RemotePCOutputScaleMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }

                        let nativeScale = RemotePCUpscalerRegistrySnapshot.scaleFactor(for: config.remotePC.modelID)
                        let effectiveMaxEdge = config.bypassSizeLimit
                            ? min(ImageUpscalerConfig.hardMaxOutputDimension, max(config.remotePC.maxOutputLongEdge, 8192))
                            : config.remotePC.maxOutputLongEdge
                        Text(
                            config.remotePC.outputScaleMode == .native && nativeScale >= 4 && effectiveMaxEdge <= 4096
                                ? "当前模型原生 \(nativeScale)x；普通页受最长边 \(effectiveMaxEdge)px 上限保护会缩回约 2.x，可在 PC 控制台调高上限或开启“解除超分尺寸限制”。"
                                : "当前策略：\(config.remotePC.outputScaleMode.subtitle)"
                        )
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }

                    NavigationLink(destination: FlagshipUpscalerStoreView()) {
                        HStack {
                            Image(systemName: "cpu")
                            Text("旗舰 AI 模型商店")
                            Spacer()
                            Text(
                                flagshipModelStore.installedOrderedList.isEmpty
                                    ? "SPAN / Real-CUGAN / PLKSR"
                                    : "已装 \(flagshipModelStore.installedOrderedList.count) 个"
                            )
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    NavigationLink(destination: RemotePCUpscalerConfigView()) {
                        HStack {
                            Image(systemName: "desktopcomputer")
                            Text("PC 显卡算力控制台")
                            Spacer()
                            Text(
                                pcStore.healthStatus?.gpu
                                    ?? (pcStore.endpoint.isConfigured ? pcStore.endpoint.summaryAddress : "RTX 3060 / chaiNNer")
                            )
                                .font(.caption)
                                .foregroundColor(pcStore.healthStatus != nil ? .green : .secondary)
                                .lineLimit(1)
                        }
                    }

                    Picker("高清原图跳过", selection: $config.smartSkipMinWidth) {
                        ForEach(UpscalerSmartSkipThreshold.allCases) { threshold in
                            Text(threshold.displayName).tag(threshold.rawValue)
                        }
                    }

                    Button {
                        onOpenAdvancedConfig()
                    } label: {
                        HStack {
                            Image(systemName: "slider.horizontal.2.square.on.square")
                            Text("画质增强高级配置与实时对比")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                } header: {
                    Text("画质超分选项")
                } footer: {
                    Text(
                        config.bypassSizeLimit
                            ? "已放宽至硬件安全上限（最高 \(ImageUpscalerConfig.hardMaxOutputPixelCount / 1_000_000)M 输出像素，仍保留实时可用内存与后台 GPU 防重启保护）。"
                            : "已按机型物理内存自适应安全上限（\(ImageUpscalerConfig.maxOutputPixelCountThreshold / 1_000_000)M 输出像素）+ Metal 瓦片低显存分块保护。"
                    )
                }
            }
            .compatScrollContentBackgroundHidden()
            .navigationTitle("画质超分与阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

/// 同步条漫 ScrollView 底层 UIScrollView 的垂直滚动条显示状态（兼容 iOS 15+，支持阅读中动态切换进度器风格而不丢失滚动位置）
private struct WebtoonScrollIndicatorSyncView: UIViewRepresentable {
    let showsIndicator: Bool

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        DispatchQueue.main.async {
            if let scrollView = Self.findTargetScrollView(from: uiView) {
                if scrollView.contentInsetAdjustmentBehavior != .never {
                    scrollView.contentInsetAdjustmentBehavior = .never
                }
                if scrollView.contentInset != .zero {
                    scrollView.contentInset = .zero
                }
                if scrollView.bounces {
                    scrollView.bounces = false
                }
                if scrollView.showsVerticalScrollIndicator != showsIndicator {
                    scrollView.showsVerticalScrollIndicator = showsIndicator
                }
            }
        }
    }

    private static func findTargetScrollView(from anchor: UIView) -> UIScrollView? {
        var current: UIView? = anchor.superview
        while let candidate = current {
            if let scrollView = candidate as? UIScrollView {
                return scrollView
            }
            current = candidate.superview
        }
        // 当挂载于 ScrollView 外层 .background 时，在近邻容器子树中检索同级 UIScrollView
        var container: UIView? = anchor.superview
        for _ in 0..<3 {
            guard let host = container else { break }
            if let found = searchFirstScrollView(in: host, maxDepth: 4) {
                return found
            }
            container = host.superview
        }
        return nil
    }

    private static func searchFirstScrollView(in root: UIView, maxDepth: Int) -> UIScrollView? {
        guard maxDepth >= 0 else { return nil }
        for sub in root.subviews {
            if let sv = sub as? UIScrollView {
                return sv
            }
            if let nested = searchFirstScrollView(in: sub, maxDepth: maxDepth - 1) {
                return nested
            }
        }
        return nil
    }
}
