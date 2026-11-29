import AudioToolbox
import SwiftUI
import UIKit

/// 自定义水平阻尼磁吸分页流式布局（基于全屏尺寸与系统原生分页引擎联动）
public final class SnapPageFlowLayout: UICollectionViewFlowLayout {
    public override init() {
        super.init()
        scrollDirection = .horizontal
        minimumLineSpacing = 0
        minimumInteritemSpacing = 0
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// 磁吸吸附滑动与零延迟即时阅读容器（基于 UICollectionView + 原生整页吸附）
/// 特性：
/// 1. 消除手势冲突：单页放大缩放时动态锁死外层横向滑动，恢复 1.0 时释放；
/// 2. 磁吸对齐：滑行减速时自动整页吸附，无半页停靠，彻底解决 RTL 与 LTR 下的反向跳页震荡；
/// 3. 单向状态驱动：精准区分手势滚动与代码导航，彻底杜绝“来回翻”死循环；
/// 4. 零延迟模式：关闭动画时以毫秒级即时跳转；
/// 5. RTL/LTR 原生感知与触觉联动。
public struct SnapPageReaderView: UIViewControllerRepresentable {
    public let pages: [MangaPage]
    public let upscalerConfig: ImageUpscalerConfig
    public let enableUpscaler: Bool
    public let transitionAfterUpscaled: Bool
    public let filterConfig: ImageFilterConfig
    public let isCompareMode: Bool
    public let isRightToLeft: Bool
    public let isVertical: Bool
    public let turningEffect: PageTurningEffect
    public let soundEnabled: Bool
    public let background: ReaderBackground
    public let texture: ReaderTextureType
    public let textureOpacity: Double
    public let textureTintOpacity: Double
    public let textureGrainDensity: Double
    public let textureTarget: ReaderTextureTarget
    public let imageOnlyBackdrop: ReaderImageOnlyBackdrop
    @Binding public var currentPageIndex: Int
    public var externalJumpNonce: Int = 0
    public let onSingleTap: () -> Void
    public var onTapLocation: ((CGPoint, Bool) -> Void)? = nil
    public let onStatusUpdate: (String) -> Void
    public var onImageLoaded: ((UIImage) -> Void)? = nil
    public var onPageReady: ((Int) -> Void)? = nil

    public init(
        pages: [MangaPage],
        upscalerConfig: ImageUpscalerConfig,
        enableUpscaler: Bool = false,
        transitionAfterUpscaled: Bool = true,
        filterConfig: ImageFilterConfig = ImageFilterConfig.defaultConfig(),
        isCompareMode: Bool,
        isRightToLeft: Bool,
        isVertical: Bool = false,
        turningEffect: PageTurningEffect,
        soundEnabled: Bool,
        background: ReaderBackground = .followSystem,
        texture: ReaderTextureType = .classic,
        textureOpacity: Double = 0.4,
        textureTintOpacity: Double = 1.0,
        textureGrainDensity: Double = 1.0,
        textureTarget: ReaderTextureTarget = .both,
        imageOnlyBackdrop: ReaderImageOnlyBackdrop = .paperTint,
        currentPageIndex: Binding<Int>,
        externalJumpNonce: Int = 0,
        onSingleTap: @escaping () -> Void,
        onTapLocation: ((CGPoint, Bool) -> Void)? = nil,
        onStatusUpdate: @escaping (String) -> Void,
        onImageLoaded: ((UIImage) -> Void)? = nil,
        onPageReady: ((Int) -> Void)? = nil
    ) {
        self.pages = pages
        self.upscalerConfig = upscalerConfig
        self.enableUpscaler = enableUpscaler
        self.transitionAfterUpscaled = transitionAfterUpscaled
        self.filterConfig = filterConfig
        self.isCompareMode = isCompareMode
        self.isRightToLeft = isRightToLeft
        self.isVertical = isVertical
        self.turningEffect = turningEffect
        self.soundEnabled = soundEnabled
        self.background = background
        self.texture = texture
        self.textureOpacity = textureOpacity
        self.textureTintOpacity = textureTintOpacity
        self.textureGrainDensity = textureGrainDensity
        self.textureTarget = textureTarget
        self.imageOnlyBackdrop = imageOnlyBackdrop
        self._currentPageIndex = currentPageIndex
        self.externalJumpNonce = externalJumpNonce
        self.onSingleTap = onSingleTap
        self.onTapLocation = onTapLocation
        self.onStatusUpdate = onStatusUpdate
        self.onImageLoaded = onImageLoaded
        self.onPageReady = onPageReady
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeUIViewController(context: Context) -> SnapPageViewController {
        let vc = SnapPageViewController(coordinator: context.coordinator)
        context.coordinator.viewController = vc
        return vc
    }

    public func updateUIViewController(_ uiViewController: SnapPageViewController, context: Context) {
        context.coordinator.parent = self

        // 1. 更新背景颜色
        uiViewController.updateBackgroundStyle(background)

        // 2. 立即更新当前可见 Cell 的超分状态、滤镜配置、对比模式、背景与纸质纹理，无需等待翻页
        uiViewController.updateVisibleCellsConfiguration(
            config: upscalerConfig,
            isEnabled: enableUpscaler,
            transitionAfterUpscaled: transitionAfterUpscaled,
            filterConfig: filterConfig,
            isCompareMode: isCompareMode,
            isRightToLeft: isRightToLeft,
            background: background,
            texture: texture,
            textureOpacity: textureOpacity,
            textureTintOpacity: textureTintOpacity,
            textureGrainDensity: textureGrainDensity,
            textureTarget: textureTarget,
            imageOnlyBackdrop: imageOnlyBackdrop
        )

        let isExternalJump = (context.coordinator.lastExternalJumpNonce != externalJumpNonce)
        if isExternalJump {
            context.coordinator.lastExternalJumpNonce = externalJumpNonce
        }

        uiViewController.applyConfiguration(
            pages: pages,
            isRightToLeft: isRightToLeft,
            isVertical: isVertical,
            isInstantMode: turningEffect == .instant,
            targetIndex: currentPageIndex,
            animated: isExternalJump ? false : (turningEffect == .snapPage),
            forceImmediate: isExternalJump
        )
    }

    public final class Coordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
        var parent: SnapPageReaderView
        weak var viewController: SnapPageViewController?
        var lastExternalJumpNonce: Int = 0
        private let feedbackGenerator = UIImpactFeedbackGenerator(style: .light)

        init(parent: SnapPageReaderView) {
            self.parent = parent
            super.init()
            self.feedbackGenerator.prepare()
        }

        public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
            parent.pages.count
        }

        public func collectionView(
            _ collectionView: UICollectionView,
            cellForItemAt indexPath: IndexPath
        ) -> UICollectionViewCell {
            guard let cell = collectionView.dequeueReusableCell(
                withReuseIdentifier: SnapPageHostingCell.reuseIdentifier,
                for: indexPath
            ) as? SnapPageHostingCell else {
                return UICollectionViewCell()
            }

            let page = parent.pages[indexPath.item]
            cell.configure(
                page: page,
                config: parent.upscalerConfig,
                isEnabled: parent.enableUpscaler,
                transitionAfterUpscaled: parent.transitionAfterUpscaled,
                filterConfig: parent.filterConfig,
                isCompareMode: parent.isCompareMode,
                isRightToLeft: parent.isRightToLeft,
                background: parent.background,
                texture: parent.texture,
                textureOpacity: parent.textureOpacity,
                textureTintOpacity: parent.textureTintOpacity,
                textureGrainDensity: parent.textureGrainDensity,
                textureTarget: parent.textureTarget,
                imageOnlyBackdrop: parent.imageOnlyBackdrop,
                onSingleTap: { [weak self] in
                    self?.parent.onSingleTap()
                },
                onTapLocation: { [weak self] normalizedPoint, isZoomed in
                    if let handler = self?.parent.onTapLocation {
                        handler(normalizedPoint, isZoomed)
                    } else {
                        self?.parent.onSingleTap()
                    }
                },
                onStatusUpdate: { [weak self] text in
                    if indexPath.item == self?.parent.currentPageIndex {
                        self?.parent.onStatusUpdate(text)
                    }
                },
                onZoomChanged: { [weak self] scale in
                    // 核心手势隔离：当单页处于放大状态时，锁死外层翻页手势，杜绝冲突！
                    self?.viewController?.setPageZoomed(scale > 1.01, forPageIndex: indexPath.item)
                },
                onImageLoaded: { [weak self] img in
                    if indexPath.item == self?.parent.currentPageIndex {
                        self?.parent.onImageLoaded?(img)
                    }
                },
                onPageReady: { [weak self] readyIndex in
                    self?.parent.onPageReady?(readyIndex)
                }
            )
            return cell
        }

        public func collectionView(
            _ collectionView: UICollectionView,
            layout collectionViewLayout: UICollectionViewLayout,
            sizeForItemAt indexPath: IndexPath
        ) -> CGSize {
            collectionView.bounds.size
        }

        // 手势开始拖拽：解除可能遗留的代码滚动状态
        public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            viewController?.isProgrammaticScrolling = false
        }

        // 惯性减速停止
        public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            viewController?.handlePageSettled()
        }

        // 慢速拖拽释放（未触发惯性减速）
        public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate {
                viewController?.handlePageSettled()
            }
        }

        // 代码动画滚动完成
        public func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            viewController?.isProgrammaticScrolling = false
            viewController?.handlePageSettled()
        }

        func playPageFeedback() {
            feedbackGenerator.impactOccurred()
            if parent.soundEnabled {
                AudioServicesPlaySystemSound(1104)
            }
        }
    }
}

public final class SnapPageViewController: UIViewController, UIGestureRecognizerDelegate {
    fileprivate let coordinator: SnapPageReaderView.Coordinator
    var collectionView: UICollectionView!
    fileprivate var layout: SnapPageFlowLayout!

    fileprivate var currentDisplayIndex: Int
    fileprivate var pages: [MangaPage] = []
    fileprivate var pendingTargetIndex: Int?
    fileprivate var isProgrammaticScrolling = false
    fileprivate var hasInitiallyPositioned = false
    fileprivate var isInstantMode: Bool
    fileprivate var isCurrentPageZoomed = false
    private var instantPanGesture: UIPanGestureRecognizer!
    private var hasTriggeredInstantStep = false

    init(coordinator: SnapPageReaderView.Coordinator) {
        self.coordinator = coordinator
        self.currentDisplayIndex = coordinator.parent.currentPageIndex
        self.pages = coordinator.parent.pages
        self.isInstantMode = (coordinator.parent.turningEffect == .instant)
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateBackgroundStyle(_ background: ReaderBackground) {
        let color: UIColor
        switch background {
        case .followSystem:
            color = .systemBackground
        case .light:
            color = .white
        case .dark:
            color = .black
        case .immersive, .texture:
            color = .clear
        }
        view.backgroundColor = color
        if isViewLoaded {
            collectionView?.backgroundColor = color
        }
    }

    /// 立即同步所有可见 Cell 的超分状态、排版方向与背景材质（关键修复：开启超分/切换模式时当前页即时生效）
    func updateVisibleCellsConfiguration(
        config: ImageUpscalerConfig,
        isEnabled: Bool,
        transitionAfterUpscaled: Bool,
        filterConfig: ImageFilterConfig = ImageFilterConfig.defaultConfig(),
        isCompareMode: Bool,
        isRightToLeft: Bool,
        background: ReaderBackground,
        texture: ReaderTextureType,
        textureOpacity: Double,
        textureTintOpacity: Double = 1.0,
        textureGrainDensity: Double = 1.0,
        textureTarget: ReaderTextureTarget,
        imageOnlyBackdrop: ReaderImageOnlyBackdrop = .paperTint
    ) {
        guard isViewLoaded, let cv = collectionView else { return }
        for cell in cv.visibleCells {
            if let hostingCell = cell as? SnapPageHostingCell {
                hostingCell.updateConfiguration(
                    config: config,
                    isEnabled: isEnabled,
                    transitionAfterUpscaled: transitionAfterUpscaled,
                    filterConfig: filterConfig,
                    isCompareMode: isCompareMode,
                    isRightToLeft: isRightToLeft,
                    background: background,
                    texture: texture,
                    textureOpacity: textureOpacity,
                    textureTintOpacity: textureTintOpacity,
                    textureGrainDensity: textureGrainDensity,
                    textureTarget: textureTarget,
                    imageOnlyBackdrop: imageOnlyBackdrop
                )
            }
        }
        let currentIndexPath = IndexPath(item: currentDisplayIndex, section: 0)
        if let currentCell = cv.cellForItem(at: currentIndexPath) as? SnapPageHostingCell {
            currentCell.updateConfiguration(
                config: config,
                isEnabled: isEnabled,
                transitionAfterUpscaled: transitionAfterUpscaled,
                filterConfig: filterConfig,
                isCompareMode: isCompareMode,
                isRightToLeft: isRightToLeft,
                background: background,
                texture: texture,
                textureOpacity: textureOpacity,
                textureTintOpacity: textureTintOpacity,
                textureGrainDensity: textureGrainDensity,
                textureTarget: textureTarget,
                imageOnlyBackdrop: imageOnlyBackdrop
            )
        }
    }

    func updateVisibleCellsCompareMode(_ isCompareMode: Bool) {
        guard isViewLoaded, let cv = collectionView else { return }
        for cell in cv.visibleCells {
            if let hostingCell = cell as? SnapPageHostingCell {
                hostingCell.updateCompareMode(isCompareMode)
            }
        }
    }

    func updateVisibleCellsBackground(
        background: ReaderBackground,
        texture: ReaderTextureType,
        textureOpacity: Double,
        textureTintOpacity: Double = 1.0,
        textureGrainDensity: Double = 1.0,
        textureTarget: ReaderTextureTarget,
        imageOnlyBackdrop: ReaderImageOnlyBackdrop = .paperTint
    ) {
        guard isViewLoaded, let cv = collectionView else { return }
        for cell in cv.visibleCells {
            if let hostingCell = cell as? SnapPageHostingCell {
                hostingCell.updateBackground(
                    background: background,
                    texture: texture,
                    textureOpacity: textureOpacity,
                    textureTintOpacity: textureTintOpacity,
                    textureGrainDensity: textureGrainDensity,
                    textureTarget: textureTarget,
                    imageOnlyBackdrop: imageOnlyBackdrop
                )
            }
        }
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        updateBackgroundStyle(coordinator.parent.background)

        layout = SnapPageFlowLayout()
        layout.scrollDirection = coordinator.parent.isVertical ? .vertical : .horizontal
        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        collectionView.backgroundColor = view.backgroundColor
        collectionView.isPagingEnabled = true
        collectionView.decelerationRate = .fast
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = false
        collectionView.contentInsetAdjustmentBehavior = .never
        collectionView.dataSource = coordinator
        collectionView.delegate = coordinator
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        collectionView.register(
            SnapPageHostingCell.self,
            forCellWithReuseIdentifier: SnapPageHostingCell.reuseIdentifier
        )

        view.addSubview(collectionView)

        // 零延迟模式专用手势：禁用跟手滑动，达到轻滑阈值后直接无动画瞬切到相邻页
        instantPanGesture = UIPanGestureRecognizer(target: self, action: #selector(handleInstantPan(_:)))
        instantPanGesture.maximumNumberOfTouches = 1
        instantPanGesture.cancelsTouchesInView = true
        instantPanGesture.delegate = self
        view.addGestureRecognizer(instantPanGesture)

        syncScrollAndGestureState()
    }

    func setPageZoomed(_ isZoomed: Bool, forPageIndex pageIndex: Int) {
        if isZoomed {
            if pageIndex == currentDisplayIndex {
                isCurrentPageZoomed = true
                syncScrollAndGestureState()
            }
        } else if pageIndex == currentDisplayIndex {
            isCurrentPageZoomed = false
            syncScrollAndGestureState()
        }
    }

    func syncScrollAndGestureState() {
        guard isViewLoaded else { return }
        if isInstantMode {
            if collectionView.isScrollEnabled {
                collectionView.isScrollEnabled = false
            }
            let allowInstantPan = !isCurrentPageZoomed && !coordinator.parent.isCompareMode
            if instantPanGesture.isEnabled != allowInstantPan {
                instantPanGesture.isEnabled = allowInstantPan
            }
        } else {
            if instantPanGesture.isEnabled {
                instantPanGesture.isEnabled = false
            }
            let shouldEnableScroll = !isCurrentPageZoomed
            if collectionView.isScrollEnabled != shouldEnableScroll {
                collectionView.isScrollEnabled = shouldEnableScroll
            }
        }
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === instantPanGesture else { return true }
        guard isInstantMode,
              !isCurrentPageZoomed,
              !coordinator.parent.isCompareMode,
              pages.count > 1 else {
            return false
        }

        let velocity = instantPanGesture.velocity(in: view)
        if coordinator.parent.isVertical {
            // 上下翻页：仅响应垂直滑动意图，水平滑动让位给边缘返回手势
            return abs(velocity.y) > abs(velocity.x) * 1.15
        } else {
            // 左右翻页：仅响应水平滑动意图
            return abs(velocity.x) > abs(velocity.y) * 1.15
        }
    }

    @objc private func handleInstantPan(_ gesture: UIPanGestureRecognizer) {
        guard isInstantMode, !isCurrentPageZoomed, !coordinator.parent.isCompareMode else { return }

        let isVertical = coordinator.parent.isVertical
        let translation = gesture.translation(in: view)
        let velocity = gesture.velocity(in: view)
        let primaryDelta = isVertical ? translation.y : translation.x
        let primaryVelocity = isVertical ? velocity.y : velocity.x
        let effectiveRTL = !isVertical && coordinator.parent.isRightToLeft

        switch gesture.state {
        case .began:
            hasTriggeredInstantStep = false

        case .changed:
            guard !hasTriggeredInstantStep else { return }
            // 位移超过 42pt 立即无动画瞬切，一次拖动仅切一页，真正做到零延迟响应
            if abs(primaryDelta) >= 42.0 {
                let wantsNext = effectiveRTL ? (primaryDelta > 0) : (primaryDelta < 0)
                hasTriggeredInstantStep = true
                commitInstantPageStep(wantsNext: wantsNext)
            }

        case .ended:
            guard !hasTriggeredInstantStep else {
                hasTriggeredInstantStep = false
                return
            }
            // 兜底短距离快速轻扫（位移 >= 18pt 且速度 >= 300pt/s）
            if abs(primaryDelta) >= 18.0 && abs(primaryVelocity) >= 300.0 {
                let wantsNext = effectiveRTL ? (primaryDelta > 0) : (primaryDelta < 0)
                commitInstantPageStep(wantsNext: wantsNext)
            }
            hasTriggeredInstantStep = false

        case .cancelled, .failed:
            hasTriggeredInstantStep = false

        default:
            break
        }
    }

    private func commitInstantPageStep(wantsNext: Bool) {
        let targetIndex = wantsNext ? (currentDisplayIndex + 1) : (currentDisplayIndex - 1)
        guard pages.indices.contains(targetIndex) else { return }

        isProgrammaticScrolling = false
        isCurrentPageZoomed = false
        currentDisplayIndex = targetIndex
        scrollToPage(at: targetIndex, animated: false, forceReposition: true)
        syncScrollAndGestureState()

        if coordinator.parent.currentPageIndex != targetIndex {
            coordinator.parent.currentPageIndex = targetIndex
        }
        coordinator.playPageFeedback()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = collectionView.bounds.size
        guard size.width > 0, size.height > 0 else { return }

        if layout.itemSize != size {
            layout.itemSize = size
            layout.invalidateLayout()
        }

        if let pending = pendingTargetIndex {
            pendingTargetIndex = nil
            scrollToPage(at: pending, animated: false)
        } else if !hasInitiallyPositioned && pages.indices.contains(currentDisplayIndex) {
            hasInitiallyPositioned = true
            scrollToPage(at: currentDisplayIndex, animated: false)
        }
    }

    func applyConfiguration(
        pages: [MangaPage],
        isRightToLeft: Bool,
        isVertical: Bool,
        isInstantMode: Bool,
        targetIndex: Int,
        animated: Bool,
        forceImmediate: Bool = false
    ) {
        guard isViewLoaded else { return }

        self.isInstantMode = isInstantMode
        syncScrollAndGestureState()

        let oldPages = self.pages
        self.pages = pages

        let targetDirection: UICollectionView.ScrollDirection = isVertical ? .vertical : .horizontal
        let semantic: UISemanticContentAttribute = (!isVertical && isRightToLeft) ? .forceRightToLeft : .forceLeftToRight
        if layout.scrollDirection != targetDirection || collectionView.semanticContentAttribute != semantic {
            layout.scrollDirection = targetDirection
            collectionView.semanticContentAttribute = semantic
            layout.invalidateLayout()
            collectionView.reloadData()
            collectionView.layoutIfNeeded()
            isCurrentPageZoomed = false
            currentDisplayIndex = targetIndex
            scrollToPage(at: targetIndex, animated: false, forceReposition: true)
            syncScrollAndGestureState()
            return
        }

        let isFirstDataLoad = (oldPages.isEmpty && !pages.isEmpty)
        if oldPages != pages {
            collectionView.reloadData()
        }

        guard pages.indices.contains(targetIndex) else { return }

        if isFirstDataLoad || !hasInitiallyPositioned {
            hasInitiallyPositioned = true
            isCurrentPageZoomed = false
            currentDisplayIndex = targetIndex
            collectionView.layoutIfNeeded()
            scrollToPage(at: targetIndex, animated: false, forceReposition: true)
            syncScrollAndGestureState()
            DispatchQueue.main.async { [weak self] in
                self?.scrollToPage(at: targetIndex, animated: false, forceReposition: true)
            }
            return
        }

        // 外部进度条或锚点显式指令直接定位：强制清掉在途滚动状态无动画直达
        if forceImmediate {
            isProgrammaticScrolling = false
            isCurrentPageZoomed = false
            currentDisplayIndex = targetIndex
            scrollToPage(at: targetIndex, animated: false, forceReposition: true)
            syncScrollAndGestureState()
            return
        }

        // 如果展示的当前页与 targetIndex 一致，则无需额外滚动
        if currentDisplayIndex == targetIndex {
            return
        }

        // 如果用户正在拖拽交互中，避免外部状态更新打断手势
        if collectionView.isTracking || collectionView.isDragging {
            return
        }

        isCurrentPageZoomed = false
        currentDisplayIndex = targetIndex
        scrollToPage(at: targetIndex, animated: animated)
        syncScrollAndGestureState()
        if !animated {
            coordinator.playPageFeedback()
        }
    }

    func scrollToPage(at index: Int, animated: Bool, forceReposition: Bool = false) {
        guard pages.indices.contains(index) else { return }
        guard collectionView.bounds.width > 0, collectionView.bounds.height > 0 else {
            pendingTargetIndex = index
            return
        }

        let indexPath = IndexPath(item: index, section: 0)

        if !forceReposition, let current = determineCurrentPageIndex(), current == index {
            isProgrammaticScrolling = false
            return
        }

        if !isInstantMode && !collectionView.isScrollEnabled {
            collectionView.isScrollEnabled = true
        }

        let scrollPosition: UICollectionView.ScrollPosition = (layout.scrollDirection == .vertical)
            ? .centeredVertically
            : .centeredHorizontally

        if animated {
            isProgrammaticScrolling = true
            collectionView.scrollToItem(at: indexPath, at: scrollPosition, animated: true)
        } else {
            isProgrammaticScrolling = false
            collectionView.scrollToItem(at: indexPath, at: scrollPosition, animated: false)
        }
    }

    func determineCurrentPageIndex() -> Int? {
        guard let cv = collectionView, cv.bounds.width > 0, cv.bounds.height > 0 else { return nil }
        let centerPoint = CGPoint(x: cv.bounds.midX, y: cv.bounds.midY)
        if let indexPath = cv.indexPathForItem(at: centerPoint) {
            return indexPath.item
        }
        let visibleIndexPaths = cv.indexPathsForVisibleItems
        guard !visibleIndexPaths.isEmpty else { return nil }
        let isVertical = (layout.scrollDirection == .vertical)
        let closest = visibleIndexPaths.min(by: { a, b in
            if isVertical {
                let centerA = cv.layoutAttributesForItem(at: a)?.center.y ?? .greatestFiniteMagnitude
                let centerB = cv.layoutAttributesForItem(at: b)?.center.y ?? .greatestFiniteMagnitude
                return abs(centerA - centerPoint.y) < abs(centerB - centerPoint.y)
            } else {
                let centerA = cv.layoutAttributesForItem(at: a)?.center.x ?? .greatestFiniteMagnitude
                let centerB = cv.layoutAttributesForItem(at: b)?.center.x ?? .greatestFiniteMagnitude
                return abs(centerA - centerPoint.x) < abs(centerB - centerPoint.x)
            }
        })
        return closest?.item
    }

    func handlePageSettled() {
        guard !isProgrammaticScrolling else { return }
        guard let newIndex = determineCurrentPageIndex() else { return }
        guard pages.indices.contains(newIndex) else { return }

        if currentDisplayIndex != newIndex {
            isCurrentPageZoomed = false
            currentDisplayIndex = newIndex
            syncScrollAndGestureState()
            if coordinator.parent.currentPageIndex != newIndex {
                coordinator.parent.currentPageIndex = newIndex
                coordinator.playPageFeedback()
            }
        }
    }
}

/// 原地复用单页容器视图：去掉 `.id(page.id)` 强制重建，复用 ZoomableImageView 与纸纹图层，
/// 切页时由外部 ComicPageSlot 同步换图并由 ZoomableImageView.resetToken 自动复位缩放比例。
private struct SnapPageRootView: View {
    let contentView: ComicPageSlotContentView

    var body: some View {
        contentView
    }
}

/// 承载 ComicPageSlotContentView 的 UICollectionViewCell（全生命周期原地复用，零整树重建）
final class SnapPageHostingCell: UICollectionViewCell {
    static let reuseIdentifier = "SnapPageHostingCell"

    private let pageSlot = ComicPageSlot()
    private var hostingController: UIHostingController<SnapPageRootView>?
    private var currentPage: MangaPage?
    private var currentConfig: ImageUpscalerConfig?
    private var currentIsEnabled: Bool = false
    private var currentTransitionAfterUpscaled: Bool = true
    private var currentFilterConfig: ImageFilterConfig = ImageFilterConfig.defaultConfig()
    private var currentIsCompareMode: Bool = false
    private var currentIsRightToLeft: Bool = false
    private var currentBackground: ReaderBackground = .followSystem
    private var currentTexture: ReaderTextureType = .classic
    private var currentTextureOpacity: Double = 0.4
    private var currentTextureTintOpacity: Double = 1.0
    private var currentTextureGrainDensity: Double = 1.0
    private var currentTextureTarget: ReaderTextureTarget = .both
    private var currentImageOnlyBackdrop: ReaderImageOnlyBackdrop = .paperTint
    private var currentOnSingleTap: (() -> Void)?
    private var currentOnTapLocation: ((CGPoint, Bool) -> Void)?
    private var currentOnStatusUpdate: ((String) -> Void)?
    private var currentOnZoomChanged: ((CGFloat) -> Void)?
    private var currentOnImageLoaded: ((UIImage) -> Void)?
    private var currentOnPageReady: ((Int) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
    }

    func configure(
        page: MangaPage,
        config: ImageUpscalerConfig,
        isEnabled: Bool,
        transitionAfterUpscaled: Bool,
        filterConfig: ImageFilterConfig = ImageFilterConfig.defaultConfig(),
        isCompareMode: Bool,
        isRightToLeft: Bool,
        background: ReaderBackground = .followSystem,
        texture: ReaderTextureType = .classic,
        textureOpacity: Double = 0.4,
        textureTintOpacity: Double = 1.0,
        textureGrainDensity: Double = 1.0,
        textureTarget: ReaderTextureTarget = .both,
        imageOnlyBackdrop: ReaderImageOnlyBackdrop = .paperTint,
        onSingleTap: @escaping () -> Void,
        onTapLocation: ((CGPoint, Bool) -> Void)? = nil,
        onStatusUpdate: @escaping (String) -> Void,
        onZoomChanged: @escaping (CGFloat) -> Void,
        onImageLoaded: ((UIImage) -> Void)? = nil,
        onPageReady: ((Int) -> Void)? = nil
    ) {
        self.currentPage = page
        self.currentConfig = config
        self.currentIsEnabled = isEnabled
        self.currentTransitionAfterUpscaled = transitionAfterUpscaled
        self.currentFilterConfig = filterConfig
        self.currentIsCompareMode = isCompareMode
        self.currentIsRightToLeft = isRightToLeft
        self.currentBackground = background
        self.currentTexture = texture
        self.currentTextureOpacity = textureOpacity
        self.currentTextureTintOpacity = textureTintOpacity
        self.currentTextureGrainDensity = textureGrainDensity
        self.currentTextureTarget = textureTarget
        self.currentImageOnlyBackdrop = imageOnlyBackdrop
        self.currentOnSingleTap = onSingleTap
        self.currentOnTapLocation = onTapLocation
        self.currentOnStatusUpdate = onStatusUpdate
        self.currentOnZoomChanged = onZoomChanged
        self.currentOnImageLoaded = onImageLoaded
        self.currentOnPageReady = onPageReady

        // 同步原地切换 Slot：命中内存缓存时 0ms 原子换图，未命中则清旧图防残影
        pageSlot.prepareForPageSwitch(
            page: page,
            config: config,
            isEnabled: isEnabled,
            filterConfig: filterConfig
        )

        let rootView = SnapPageRootView(contentView: buildPageView())
        let hostBgColor = ReaderTextureCache.resolvedHostUIColor(
            background: background,
            texture: texture,
            tintOpacity: textureTintOpacity,
            textureTarget: textureTarget,
            imageOnlyBackdrop: imageOnlyBackdrop
        )

        if let existing = hostingController {
            existing.view.backgroundColor = hostBgColor
            existing.rootView = rootView
        } else {
            let hc = UIHostingController(rootView: rootView)
            hc.view.backgroundColor = hostBgColor
            if #available(iOS 16.4, *) {
                hc.safeAreaRegions = []
            }
            hc.view.frame = contentView.bounds
            hc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            contentView.addSubview(hc.view)
            hostingController = hc
        }
    }

    /// 全面动态同步页面超分配置、排版方向与背景材质（关键修复：开启超分/切换模式时当前页即时生效）
    func updateConfiguration(
        config: ImageUpscalerConfig,
        isEnabled: Bool,
        transitionAfterUpscaled: Bool,
        filterConfig: ImageFilterConfig = ImageFilterConfig.defaultConfig(),
        isCompareMode: Bool,
        isRightToLeft: Bool,
        background: ReaderBackground,
        texture: ReaderTextureType,
        textureOpacity: Double,
        textureTintOpacity: Double = 1.0,
        textureGrainDensity: Double = 1.0,
        textureTarget: ReaderTextureTarget,
        imageOnlyBackdrop: ReaderImageOnlyBackdrop = .paperTint
    ) {
        guard currentPage != nil else { return }

        let upscalerChanged = currentConfig != config
            || currentIsEnabled != isEnabled
            || currentTransitionAfterUpscaled != transitionAfterUpscaled
            || currentFilterConfig != filterConfig
            || currentIsCompareMode != isCompareMode

        let layoutChanged = currentIsRightToLeft != isRightToLeft

        let backgroundChanged = currentBackground != background
            || currentTexture != texture
            || currentTextureOpacity != textureOpacity
            || currentTextureTintOpacity != textureTintOpacity
            || currentTextureGrainDensity != textureGrainDensity
            || currentTextureTarget != textureTarget
            || currentImageOnlyBackdrop != imageOnlyBackdrop

        guard upscalerChanged || layoutChanged || backgroundChanged else {
            return
        }

        self.currentConfig = config
        self.currentIsEnabled = isEnabled
        self.currentTransitionAfterUpscaled = transitionAfterUpscaled
        self.currentFilterConfig = filterConfig
        self.currentIsCompareMode = isCompareMode
        self.currentIsRightToLeft = isRightToLeft
        self.currentBackground = background
        self.currentTexture = texture
        self.currentTextureOpacity = textureOpacity
        self.currentTextureTintOpacity = textureTintOpacity
        self.currentTextureGrainDensity = textureGrainDensity
        self.currentTextureTarget = textureTarget
        self.currentImageOnlyBackdrop = imageOnlyBackdrop

        if let existing = hostingController {
            existing.view.backgroundColor = ReaderTextureCache.resolvedHostUIColor(
                background: background,
                texture: texture,
                tintOpacity: textureTintOpacity,
                textureTarget: textureTarget,
                imageOnlyBackdrop: imageOnlyBackdrop
            )
            existing.rootView = SnapPageRootView(contentView: buildPageView())
        }
    }

    func updateCompareMode(_ isCompareMode: Bool) {
        guard currentPage != nil, currentIsCompareMode != isCompareMode else { return }
        self.currentIsCompareMode = isCompareMode
        if let existing = hostingController {
            existing.rootView = SnapPageRootView(contentView: buildPageView())
        }
    }

    func updateBackground(
        background: ReaderBackground,
        texture: ReaderTextureType,
        textureOpacity: Double,
        textureTintOpacity: Double = 1.0,
        textureGrainDensity: Double = 1.0,
        textureTarget: ReaderTextureTarget,
        imageOnlyBackdrop: ReaderImageOnlyBackdrop = .paperTint
    ) {
        updateConfiguration(
            config: currentConfig ?? ImageUpscalerConfig(),
            isEnabled: currentIsEnabled,
            transitionAfterUpscaled: currentTransitionAfterUpscaled,
            isCompareMode: currentIsCompareMode,
            isRightToLeft: currentIsRightToLeft,
            background: background,
            texture: texture,
            textureOpacity: textureOpacity,
            textureTintOpacity: textureTintOpacity,
            textureGrainDensity: textureGrainDensity,
            textureTarget: textureTarget,
            imageOnlyBackdrop: imageOnlyBackdrop
        )
    }

    private func buildPageView() -> ComicPageSlotContentView {
        guard let page = currentPage, let config = currentConfig else {
            return ComicPageSlotContentView(
                slot: pageSlot,
                page: MangaPage(index: 0, imageURL: ""),
                config: ImageUpscalerConfig(),
                isEnabled: false,
                transitionAfterUpscaled: true,
                filterConfig: ImageFilterConfig.defaultConfig(),
                isCompareMode: false,
                showSpineShadow: false,
                isRightToLeft: false,
                isVerticalPaging: false,
                background: currentBackground,
                texture: currentTexture,
                textureOpacity: currentTextureOpacity,
                textureTintOpacity: currentTextureTintOpacity,
                textureGrainDensity: currentTextureGrainDensity,
                textureTarget: currentTextureTarget,
                imageOnlyBackdrop: currentImageOnlyBackdrop,
                showDividingLine: true,
                onSingleTap: {},
                onTapLocation: nil,
                onStatusUpdate: { _ in }
            )
        }
        return ComicPageSlotContentView(
            slot: pageSlot,
            page: page,
            config: config,
            isEnabled: currentIsEnabled,
            transitionAfterUpscaled: currentTransitionAfterUpscaled,
            filterConfig: currentFilterConfig,
            isCompareMode: currentIsCompareMode,
            showSpineShadow: false,
            isRightToLeft: currentIsRightToLeft,
            isVerticalPaging: false,
            background: currentBackground,
            texture: currentTexture,
            textureOpacity: currentTextureOpacity,
            textureTintOpacity: currentTextureTintOpacity,
            textureGrainDensity: currentTextureGrainDensity,
            textureTarget: currentTextureTarget,
            imageOnlyBackdrop: currentImageOnlyBackdrop,
            showDividingLine: true,
            onSingleTap: currentOnSingleTap ?? {},
            onTapLocation: currentOnTapLocation,
            onStatusUpdate: currentOnStatusUpdate ?? { _ in },
            onZoomChanged: currentOnZoomChanged,
            onImageLoaded: currentOnImageLoaded,
            onPageReady: currentOnPageReady
        )
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let hcView = hostingController?.view, hcView.frame != contentView.bounds {
            hcView.frame = contentView.bounds
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        currentPage = nil
        backgroundColor = .clear
        contentView.backgroundColor = .clear
    }
}
