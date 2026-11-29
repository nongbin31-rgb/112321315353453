import AudioToolbox
import SwiftUI
import UIKit

/// 层叠覆盖翻页阅读容器（Cover Page Transition）
///
/// 特性与物理模型：
/// 1. 纸页抽离与覆盖：
///    - 翻下一页时：下层页面静止在底层，当前页（顶层）随手势平移抽离移出屏幕，边缘投射自然落影；
///    - 翻上一页时：当前页静止在底层，上一页（顶层）从屏幕外侧平移滑入覆盖当前页，边缘投射自然落影；
/// 2. 日漫 (RTL) 与美漫 (LTR) 手势与极性精准双向映射；
/// 3. 动态手势隔离：单页放大缩放时动态锁死外层平移手势，杜绝冲突；
/// 4. 纯矢量 2D 渐变落影（CAGradientLayer），零离屏渲染开销，在所有设备上保持 60/120fps 满帧；
/// 5. 翻页时伴随 Taptic Engine 微触觉与拟真翻书轻音；
/// 6. 完备的外部跳页（Slider / 上下话）平滑转场队列。
public struct CoverPageReaderView: UIViewControllerRepresentable {
    public let pages: [MangaPage]
    public let upscalerConfig: ImageUpscalerConfig
    public let enableUpscaler: Bool
    public let transitionAfterUpscaled: Bool
    public let filterConfig: ImageFilterConfig
    public let isCompareMode: Bool
    public let isRightToLeft: Bool
    public let isVertical: Bool
    public let soundEnabled: Bool
    public let background: ReaderBackground
    public let texture: ReaderTextureType
    public let textureOpacity: Double
    public let textureTintOpacity: Double
    public let textureGrainDensity: Double
    public let textureTarget: ReaderTextureTarget
    public let imageOnlyBackdrop: ReaderImageOnlyBackdrop
    public let showDividingLine: Bool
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
        soundEnabled: Bool,
        background: ReaderBackground = .followSystem,
        texture: ReaderTextureType = .classic,
        textureOpacity: Double = 0.4,
        textureTintOpacity: Double = 1.0,
        textureGrainDensity: Double = 1.0,
        textureTarget: ReaderTextureTarget = .both,
        imageOnlyBackdrop: ReaderImageOnlyBackdrop = .paperTint,
        showDividingLine: Bool = true,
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
        self.soundEnabled = soundEnabled
        self.background = background
        self.texture = texture
        self.textureOpacity = textureOpacity
        self.textureTintOpacity = textureTintOpacity
        self.textureGrainDensity = textureGrainDensity
        self.textureTarget = textureTarget
        self.imageOnlyBackdrop = imageOnlyBackdrop
        self.showDividingLine = showDividingLine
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

    public func makeUIViewController(context: Context) -> CoverPageViewController {
        let vc = CoverPageViewController(coordinator: context.coordinator)
        context.coordinator.viewController = vc
        return vc
    }

    public func updateUIViewController(_ uiViewController: CoverPageViewController, context: Context) {
        context.coordinator.parent = self

        // 1. 同步背景风格
        uiViewController.updateBackgroundStyle(background)

        // 2. 动态更新当前可见子页面的超分状态、滤镜配置、对比模式、背景与纸质纹理
        uiViewController.updateVisibleControllersConfiguration(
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
            imageOnlyBackdrop: imageOnlyBackdrop,
            showDividingLine: showDividingLine
        )

        // 3. 初始装载或当外部修改了页码（例如进度条跳转/返回原点锚点）时，请求即时直达或平滑转场
        let isExternalJump = (context.coordinator.lastExternalJumpNonce != externalJumpNonce)
        if isExternalJump {
            context.coordinator.lastExternalJumpNonce = externalJumpNonce
        }
        uiViewController.ensureInitialPageOrNavigate(to: currentPageIndex, preferAnimated: !isExternalJump)
    }

    // MARK: - Coordinator

    public final class Coordinator: NSObject {
        var parent: CoverPageReaderView
        weak var viewController: CoverPageViewController?
        var lastExternalJumpNonce: Int = 0

        init(parent: CoverPageReaderView) {
            self.parent = parent
            super.init()
        }
    }
}

// MARK: - CoverPageViewController

public final class CoverPageViewController: UIViewController, UIGestureRecognizerDelegate {
    private let coordinator: CoverPageReaderView.Coordinator
    private var parentConfig: CoverPageReaderView { coordinator.parent }

    public private(set) var currentDisplayIndex: Int = 0

    // 视图图层结构：
    // containerView (裁剪边界)
    // ├── prefetchSlotView (最底层不可见预热槽，静止时 alpha = 0 不占 GPU 合成，提前完成邻页建树与布局)
    // ├── bottomSlotView   (下层固定页容器)
    // └── topSlotView      (上层滑动页容器，带右侧/左侧/底部落影)
    //     └── shadowGradientLayer (纸页边缘投影)
    private let containerView = UIView()
    private let prefetchSlotView = UIView()
    private let bottomSlotView = UIView()
    private let topSlotView = UIView()
    private let shadowGradientLayer = CAGradientLayer()
    private let shadowWidth: CGFloat = 24.0

    private var activeVC: ComicPageHostingController?
    private var incomingVC: ComicPageHostingController?
    private var prefetchedVCs: [Int: ComicPageHostingController] = [:]
    private var cachedPagesSignature: String = ""
    private var prefetchScheduleGeneration: UInt64 = 0

    private var panGesture: UIPanGestureRecognizer!
    private var isTransitioning = false
    private var isZoomed = false
    private var inFlightTargetIndex: Int?
    private var pendingTargetIndex: Int?

    // 手势拖拽会话状态
    private enum TransitionIntent {
        case none
        case toNext
        case toPrev
    }
    private var activeIntent: TransitionIntent = .none
    private var targetIndex: Int = -1
    private var isAtBoundary: Bool = false
    private var initialTopOffset: CGFloat = 0

    private let feedbackGenerator = UIImpactFeedbackGenerator(style: .light)

    public init(coordinator: CoverPageReaderView.Coordinator) {
        self.coordinator = coordinator
        self.currentDisplayIndex = coordinator.parent.currentPageIndex
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        setupViews()
        setupGestures()
        feedbackGenerator.prepare()

        // 初始化加载首屏
        if parentConfig.pages.indices.contains(currentDisplayIndex) {
            displayPage(at: currentDisplayIndex)
        }
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        containerView.frame = view.bounds
        prefetchSlotView.frame = containerView.bounds
        bottomSlotView.frame = containerView.bounds
        for vc in prefetchedVCs.values where vc.view.frame != prefetchSlotView.bounds {
            vc.view.frame = prefetchSlotView.bounds
        }
        // 如果不在手势或动画中，确保 topSlotView 紧贴容器
        if !isTransitioning {
            topSlotView.frame = containerView.bounds
            activeVC?.view.frame = topSlotView.bounds
        }
        updateShadowFrame()
    }

    private func setupViews() {
        view.backgroundColor = .black

        containerView.clipsToBounds = true
        containerView.backgroundColor = .clear
        view.addSubview(containerView)

        prefetchSlotView.clipsToBounds = true
        prefetchSlotView.backgroundColor = .clear
        prefetchSlotView.isUserInteractionEnabled = false
        prefetchSlotView.alpha = 0.0
        containerView.addSubview(prefetchSlotView)

        bottomSlotView.clipsToBounds = true
        bottomSlotView.backgroundColor = .clear
        containerView.addSubview(bottomSlotView)

        // topSlotView 不能 clipsToBounds，以使外延的落影层能够投射到 bottomSlotView 上
        topSlotView.clipsToBounds = false
        topSlotView.backgroundColor = .clear
        containerView.addSubview(topSlotView)

        // 纸页边缘柔和落影渐变层
        shadowGradientLayer.opacity = 0.0
        topSlotView.layer.addSublayer(shadowGradientLayer)
    }

    private func setupGestures() {
        panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        panGesture.delegate = self
        panGesture.maximumNumberOfTouches = 1
        view.addGestureRecognizer(panGesture)
    }

    // MARK: - 背景风格更新

    public func updateBackgroundStyle(_ background: ReaderBackground) {
        switch background {
        case .followSystem:
            view.backgroundColor = .systemBackground
        case .light:
            view.backgroundColor = .white
        case .dark:
            view.backgroundColor = .black
        case .immersive, .texture:
            view.backgroundColor = .clear
        }
    }

    // MARK: - 动态配置更新

    public func updateVisibleControllersConfiguration(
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
        imageOnlyBackdrop: ReaderImageOnlyBackdrop = .paperTint,
        showDividingLine: Bool
    ) {
        activeVC?.updateConfiguration(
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
            imageOnlyBackdrop: imageOnlyBackdrop,
            showDividingLine: showDividingLine
        )
        incomingVC?.updateConfiguration(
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
            imageOnlyBackdrop: imageOnlyBackdrop,
            showDividingLine: showDividingLine
        )
        for prefetched in prefetchedVCs.values {
            prefetched.updateConfiguration(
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
                imageOnlyBackdrop: imageOnlyBackdrop,
                showDividingLine: showDividingLine
            )
        }
    }

    // MARK: - 邻页控制器预热缓存

    private var currentPagesSignature: String {
        let count = parentConfig.pages.count
        let firstID = parentConfig.pages.first?.id ?? ""
        let lastID = parentConfig.pages.last?.id ?? ""
        return "\(count)::\(firstID)::\(lastID)"
    }

    private func invalidatePrefetchCacheIfPagesChanged() {
        let sig = currentPagesSignature
        guard sig != cachedPagesSignature else { return }
        cachedPagesSignature = sig
        clearPrefetchedControllers()
    }

    private func clearPrefetchedControllers() {
        prefetchScheduleGeneration &+= 1
        for vc in prefetchedVCs.values {
            detachAndRemove(vc)
        }
        prefetchedVCs.removeAll()
    }

    private func detachAndRemove(_ vc: ComicPageHostingController) {
        vc.willMove(toParent: nil)
        vc.view.removeFromSuperview()
        vc.removeFromParent()
    }

    private func parkInPrefetchCache(_ vc: ComicPageHostingController, for index: Int) {
        guard parentConfig.pages.indices.contains(index),
              abs(index - currentDisplayIndex) <= 1,
              index != currentDisplayIndex else {
            detachAndRemove(vc)
            return
        }
        if let existing = prefetchedVCs[index], existing !== vc {
            detachAndRemove(existing)
        }
        if vc.parent !== self {
            addChild(vc)
            vc.didMove(toParent: self)
        }
        vc.view.removeFromSuperview()
        vc.view.frame = prefetchSlotView.bounds
        vc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        prefetchSlotView.addSubview(vc.view)
        prefetchedVCs[index] = vc
    }

    private func takeOrCreateViewController(for index: Int) -> ComicPageHostingController? {
        invalidatePrefetchCacheIfPagesChanged()
        if let cached = prefetchedVCs.removeValue(forKey: index) {
            return cached
        }
        return createViewController(for: index)
    }

    private func scheduleNeighborPrefetch() {
        invalidatePrefetchCacheIfPagesChanged()
        let center = currentDisplayIndex
        let keepIndices = Set([center - 1, center + 1].filter { parentConfig.pages.indices.contains($0) })

        for (idx, vc) in prefetchedVCs where !keepIndices.contains(idx) {
            detachAndRemove(vc)
            prefetchedVCs.removeValue(forKey: idx)
        }

        prefetchScheduleGeneration &+= 1
        let gen = prefetchScheduleGeneration
        // 优先错峰预热下一页，再预热上一页，避开当前翻页收尾帧
        let orderedTargets = [center + 1, center - 1].filter { keepIndices.contains($0) && prefetchedVCs[$0] == nil }
        guard !orderedTargets.isEmpty else { return }

        for (step, idx) in orderedTargets.enumerated() {
            let delay = Double(step) * 0.04
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self,
                      self.prefetchScheduleGeneration == gen,
                      !self.isTransitioning,
                      self.activeIntent == .none,
                      self.currentDisplayIndex == center,
                      self.prefetchedVCs[idx] == nil,
                      self.activeVC?.pageIndex != idx,
                      self.incomingVC?.pageIndex != idx,
                      let vc = self.createViewController(for: idx) else {
                    return
                }
                self.addChild(vc)
                vc.view.frame = self.prefetchSlotView.bounds
                vc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                self.prefetchSlotView.addSubview(vc.view)
                vc.didMove(toParent: self)
                self.prefetchedVCs[idx] = vc
            }
        }
    }

    // MARK: - 页面装载与展示

    private func displayPage(at index: Int) {
        guard parentConfig.pages.indices.contains(index) else { return }
        invalidatePrefetchCacheIfPagesChanged()

        // 移除原有控制器
        if let old = activeVC {
            detachAndRemove(old)
            activeVC = nil
        }

        guard let newVC = takeOrCreateViewController(for: index) else { return }
        if newVC.parent !== self {
            addChild(newVC)
            newVC.didMove(toParent: self)
        }
        newVC.view.removeFromSuperview()
        newVC.view.frame = topSlotView.bounds
        newVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        topSlotView.addSubview(newVC.view)

        activeVC = newVC
        currentDisplayIndex = index
        isZoomed = false
        topSlotView.transform = .identity
        shadowGradientLayer.opacity = 0.0
        scheduleNeighborPrefetch()
    }

    private func createViewController(for index: Int) -> ComicPageHostingController? {
        guard parentConfig.pages.indices.contains(index) else { return nil }
        let page = parentConfig.pages[index]

        return ComicPageHostingController(
            pageIndex: index,
            page: page,
            config: parentConfig.upscalerConfig,
            isEnabled: parentConfig.enableUpscaler,
            transitionAfterUpscaled: parentConfig.transitionAfterUpscaled,
            filterConfig: parentConfig.filterConfig,
            isCompareMode: parentConfig.isCompareMode,
            showSpineShadow: false,
            isRightToLeft: parentConfig.isRightToLeft,
            background: parentConfig.background,
            texture: parentConfig.texture,
            textureOpacity: parentConfig.textureOpacity,
            textureTintOpacity: parentConfig.textureTintOpacity,
            textureGrainDensity: parentConfig.textureGrainDensity,
            textureTarget: parentConfig.textureTarget,
            imageOnlyBackdrop: parentConfig.imageOnlyBackdrop,
            showDividingLine: parentConfig.showDividingLine,
            onSingleTap: { [weak self] in
                self?.parentConfig.onSingleTap()
            },
            onTapLocation: { [weak self] normalizedPoint, isZoomed in
                if let handler = self?.parentConfig.onTapLocation {
                    handler(normalizedPoint, isZoomed)
                } else {
                    self?.parentConfig.onSingleTap()
                }
            },
            onStatusUpdate: { [weak self] text in
                if index == self?.currentDisplayIndex {
                    self?.parentConfig.onStatusUpdate(text)
                }
            },
            onZoomChanged: { [weak self] scale in
                // 核心手势隔离：仅当当前展示页处于放大模式时禁用翻页手势，防止邻页状态干扰
                if index == self?.currentDisplayIndex {
                    self?.isZoomed = (scale > 1.01)
                }
            },
            onImageLoaded: { [weak self] img in
                if index == self?.currentDisplayIndex {
                    self?.parentConfig.onImageLoaded?(img)
                }
            },
            onPageReady: { [weak self] readyIndex in
                self?.parentConfig.onPageReady?(readyIndex)
            }
        )
    }

    // MARK: - 手势代理 (UIGestureRecognizerDelegate)

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGesture {
            // 放大状态或正在程序化动画时禁止手势介入
            if isZoomed || isTransitioning { return false }

            let v = panGesture.velocity(in: view)
            if parentConfig.isVertical {
                // 上下翻页：水平意图强于垂直意图时不响应（让位给侧滑返回）
                if abs(v.x) > abs(v.y) { return false }
            } else {
                // 左右翻页：垂直意图强于水平意图时不响应（避免打扰系统控制中心或上下滑动）
                if abs(v.y) > abs(v.x) { return false }
            }
            return true
        }
        return true
    }

    private func slotTransform(for offset: CGFloat) -> CGAffineTransform {
        parentConfig.isVertical
            ? CGAffineTransform(translationX: 0, y: offset)
            : CGAffineTransform(translationX: offset, y: 0)
    }

    // MARK: - 交互式平移手势处理 (Interactive Pan)

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let isVertical = parentConfig.isVertical
        let totalSpan = isVertical ? view.bounds.height : view.bounds.width
        guard totalSpan > 0 else { return }

        let translation = gesture.translation(in: view)
        let velocity = gesture.velocity(in: view)
        let primaryDelta = isVertical ? translation.y : translation.x
        let primaryVelocity = isVertical ? velocity.y : velocity.x

        switch gesture.state {
        case .began:
            activeIntent = .none
            isAtBoundary = false
            pendingTargetIndex = nil
            inFlightTargetIndex = nil

        case .changed:
            if activeIntent == .none {
                // 根据初次移动位移方向确定本次翻页意图
                let effectiveRTL = !isVertical && parentConfig.isRightToLeft
                if abs(primaryDelta) > 6.0 {
                    // 垂直上→下 / 水平 LTR：负向拖（上滑/左滑）读下一页，正向拖（下滑/右滑）读上一页
                    // 水平 RTL（日漫）：向右拖读下一页，向左拖读上一页
                    let wantsNext = effectiveRTL ? (primaryDelta > 0) : (primaryDelta < 0)
                    activeIntent = wantsNext ? .toNext : .toPrev
                    targetIndex = wantsNext ? (currentDisplayIndex + 1) : (currentDisplayIndex - 1)

                    if !parentConfig.pages.indices.contains(targetIndex) {
                        isAtBoundary = true
                    } else {
                        isAtBoundary = false
                        beginInteractiveTransition(wantsNext: wantsNext, targetIndex: targetIndex)
                    }
                }
            }

            if activeIntent != .none {
                if isAtBoundary {
                    // 处于图书首尾边界：施加 0.2 阻尼橡皮筋弹性拉伸
                    let damped = primaryDelta * 0.2
                    topSlotView.transform = slotTransform(for: damped)
                } else {
                    updateInteractiveTransition(primaryDelta: primaryDelta, totalSpan: totalSpan)
                }
            }

        case .ended, .cancelled:
            if activeIntent != .none {
                if isAtBoundary {
                    // 边界弹性复位
                    UIView.animate(
                        withDuration: 0.25,
                        delay: 0,
                        options: [.curveEaseOut],
                        animations: {
                            self.topSlotView.transform = .identity
                        },
                        completion: { _ in
                            self.activeIntent = .none
                        }
                    )
                } else {
                    finishInteractiveTransition(
                        primaryDelta: primaryDelta,
                        primaryVelocity: primaryVelocity,
                        totalSpan: totalSpan
                    )
                }
            }

        default:
            break
        }
    }

    // MARK: - 交互式翻页生命周期

    private func beginInteractiveTransition(wantsNext: Bool, targetIndex: Int) {
        guard let nextVC = takeOrCreateViewController(for: targetIndex), let current = activeVC else { return }

        incomingVC = nextVC
        let needsAddChild = (nextVC.parent !== self)
        if needsAddChild {
            addChild(nextVC)
        }
        nextVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        let isVertical = parentConfig.isVertical
        let effectiveRTL = !isVertical && parentConfig.isRightToLeft
        let totalSpan = isVertical ? view.bounds.height : view.bounds.width

        if wantsNext {
            // 【翻下一页】：
            // 当前页 (activeVC) 位于上层 (topSlotView)，跟随手指滑出
            // 下一页 (incomingVC) 预置于底层 (bottomSlotView)，静止不动
            nextVC.view.removeFromSuperview()
            nextVC.view.frame = bottomSlotView.bounds
            bottomSlotView.addSubview(nextVC.view)
            if needsAddChild {
                nextVC.didMove(toParent: self)
            }

            // 设置边缘投影：
            // 垂直：当前页向上滑出，底边缘向下投射落影
            // 水平 LTR：向右边缘投射；水平 RTL：向左边缘投射
            configureShadow(isVertical: isVertical, edgeIsRight: !effectiveRTL)
            initialTopOffset = 0
            topSlotView.transform = .identity
        } else {
            // 【翻上一页】：
            // 当前页 (activeVC) 位于底层 (bottomSlotView)，静止不动
            // 上一页 (incomingVC) 位于上层 (topSlotView)，从屏幕外侧滑入覆盖当前页
            current.view.removeFromSuperview()
            current.view.frame = bottomSlotView.bounds
            bottomSlotView.addSubview(current.view)

            nextVC.view.removeFromSuperview()
            nextVC.view.frame = topSlotView.bounds
            topSlotView.addSubview(nextVC.view)
            if needsAddChild {
                nextVC.didMove(toParent: self)
            }

            configureShadow(isVertical: isVertical, edgeIsRight: !effectiveRTL)

            // 上一页初始放置在屏幕外侧（垂直：顶部外侧 -height；水平：±width）
            let startOffset = effectiveRTL ? totalSpan : -totalSpan
            initialTopOffset = startOffset
            topSlotView.transform = slotTransform(for: startOffset)
        }

        shadowGradientLayer.opacity = 1.0
        updateShadowFrame()
    }

    private func updateInteractiveTransition(primaryDelta: CGFloat, totalSpan: CGFloat) {
        let effectiveRTL = !parentConfig.isVertical && parentConfig.isRightToLeft

        if activeIntent == .toNext {
            // 翻下一页：限制滑出方向
            let offset: CGFloat
            if effectiveRTL {
                offset = max(0, min(totalSpan, primaryDelta))
            } else {
                offset = min(0, max(-totalSpan, primaryDelta))
            }
            topSlotView.transform = slotTransform(for: offset)

            // 越接近滑出完毕，阴影稍微变淡
            let progress = abs(offset) / totalSpan
            shadowGradientLayer.opacity = Float(1.0 - progress * 0.3)
        } else if activeIntent == .toPrev {
            // 翻上一页：从屏幕外滑入 (initialTopOffset + primaryDelta)
            let offset: CGFloat
            if effectiveRTL {
                offset = max(0, min(totalSpan, initialTopOffset + primaryDelta))
            } else {
                offset = min(0, max(-totalSpan, initialTopOffset + primaryDelta))
            }
            topSlotView.transform = slotTransform(for: offset)

            let progress = 1.0 - (abs(offset) / totalSpan)
            shadowGradientLayer.opacity = Float(0.5 + progress * 0.5)
        }
    }

    private func finishInteractiveTransition(
        primaryDelta: CGFloat,
        primaryVelocity: CGFloat,
        totalSpan: CGFloat
    ) {
        let effectiveRTL = !parentConfig.isVertical && parentConfig.isRightToLeft
        let committed: Bool

        if activeIntent == .toNext {
            let moved = effectiveRTL ? primaryDelta : -primaryDelta
            let vel = effectiveRTL ? primaryVelocity : -primaryVelocity
            committed = (moved > totalSpan * 0.22) || (vel > 350)
        } else {
            let moved = effectiveRTL ? -primaryDelta : primaryDelta
            let vel = effectiveRTL ? -primaryVelocity : primaryVelocity
            committed = (moved > totalSpan * 0.22) || (vel > 350)
        }

        isTransitioning = true

        let targetOffset: CGFloat
        if activeIntent == .toNext {
            // Commit: 移出屏幕；Cancel: 弹回 0
            if committed {
                targetOffset = effectiveRTL ? totalSpan : -totalSpan
            } else {
                targetOffset = 0
            }
        } else {
            // Commit: 完全覆盖到 0；Cancel: 弹回屏幕外
            if committed {
                targetOffset = 0
            } else {
                targetOffset = initialTopOffset
            }
        }

        let duration: TimeInterval = 0.26
        UIView.animate(
            withDuration: duration,
            delay: 0,
            options: [.curveEaseOut],
            animations: {
                self.topSlotView.transform = self.slotTransform(for: targetOffset)
                if !committed && self.activeIntent == .toPrev {
                    self.shadowGradientLayer.opacity = 0.0
                }
            },
            completion: { _ in
                self.completeTransition(committed: committed)
            }
        )
    }

    private func completeTransition(committed: Bool) {
        isTransitioning = false

        if committed {
            playPageFeedback()

            let oldActive = activeVC
            let newActive = incomingVC

            if activeIntent == .toNext {
                if let newActive {
                    newActive.view.removeFromSuperview()
                    newActive.view.frame = topSlotView.bounds
                    topSlotView.addSubview(newActive.view)
                    activeVC = newActive
                }
            } else {
                activeVC = newActive
            }

            currentDisplayIndex = targetIndex
            isZoomed = false

            // 将刚滑出的旧页直接停放到邻页缓存池（往回翻时零开销瞬出）
            if let oldActive, oldActive !== activeVC {
                parkInPrefetchCache(oldActive, for: oldActive.pageIndex)
            }

            coordinator.parent.currentPageIndex = targetIndex
        } else {
            // 取消翻页：还原层级并将预热好的 incomingVC 放回缓存池，避免重复销毁重建
            if activeIntent == .toPrev {
                if let incoming = incomingVC {
                    parkInPrefetchCache(incoming, for: incoming.pageIndex)
                }

                if let current = activeVC {
                    current.view.removeFromSuperview()
                    current.view.frame = topSlotView.bounds
                    topSlotView.addSubview(current.view)
                }
            } else {
                if let incoming = incomingVC {
                    parkInPrefetchCache(incoming, for: incoming.pageIndex)
                }
            }
        }

        incomingVC = nil
        activeIntent = .none
        inFlightTargetIndex = nil
        topSlotView.transform = .identity
        shadowGradientLayer.opacity = 0.0

        // 无条件消费并清空排队导航，避免与当前页相等的旧请求残留并在下次手势翻页后回跳
        let queuedTarget = pendingTargetIndex
        pendingTargetIndex = nil
        if let nextTarget = queuedTarget, nextTarget != currentDisplayIndex {
            requestNavigation(to: nextTarget, animated: false)
        } else {
            scheduleNeighborPrefetch()
        }
    }

    // MARK: - 阴影配置 (CAGradientLayer)

    private func configureShadow(isVertical: Bool, edgeIsRight: Bool) {
        let darkColor = UIColor.black.withAlphaComponent(0.36).cgColor
        let lightColor = UIColor.black.withAlphaComponent(0.0).cgColor

        if isVertical {
            // 上下翻页：顶层页底边向下投射柔和阴影
            shadowGradientLayer.colors = [darkColor, lightColor]
            shadowGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
            shadowGradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        } else if edgeIsRight {
            shadowGradientLayer.colors = [darkColor, lightColor]
            shadowGradientLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
            shadowGradientLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        } else {
            shadowGradientLayer.colors = [lightColor, darkColor]
            shadowGradientLayer.startPoint = CGPoint(x: 0.0, y: 0.5)
            shadowGradientLayer.endPoint = CGPoint(x: 1.0, y: 0.5)
        }
    }

    private func updateShadowFrame() {
        let isVertical = parentConfig.isVertical
        let w = topSlotView.bounds.width
        let h = topSlotView.bounds.height

        if isVertical {
            shadowGradientLayer.frame = CGRect(
                x: 0,
                y: h,
                width: w,
                height: shadowWidth
            )
            return
        }

        let isRTL = parentConfig.isRightToLeft
        let edgeIsRight = !isRTL
        if edgeIsRight {
            shadowGradientLayer.frame = CGRect(
                x: w,
                y: 0,
                width: shadowWidth,
                height: h
            )
        } else {
            shadowGradientLayer.frame = CGRect(
                x: -shadowWidth,
                y: 0,
                width: shadowWidth,
                height: h
            )
        }
    }

    // MARK: - 程序化页面导航 (外部 Slider/按钮跳转)

    public func requestNavigation(to newIndex: Int, animated: Bool) {
        guard parentConfig.pages.indices.contains(newIndex), newIndex != currentDisplayIndex else {
            return
        }

        if isTransitioning {
            if inFlightTargetIndex != newIndex {
                pendingTargetIndex = newIndex
            }
            return
        }

        guard animated else {
            inFlightTargetIndex = nil
            pendingTargetIndex = nil
            displayPage(at: newIndex)
            return
        }

        isTransitioning = true
        inFlightTargetIndex = newIndex
        let wantsNext = newIndex > currentDisplayIndex
        targetIndex = newIndex
        activeIntent = wantsNext ? .toNext : .toPrev

        beginInteractiveTransition(wantsNext: wantsNext, targetIndex: newIndex)

        let isVertical = parentConfig.isVertical
        let totalSpan = isVertical ? view.bounds.height : view.bounds.width
        let effectiveRTL = !isVertical && parentConfig.isRightToLeft
        let endOffset: CGFloat
        if wantsNext {
            endOffset = effectiveRTL ? totalSpan : -totalSpan
        } else {
            endOffset = 0
        }

        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            options: [.curveEaseInOut],
            animations: {
                self.topSlotView.transform = self.slotTransform(for: endOffset)
            },
            completion: { _ in
                self.completeTransition(committed: true)
            }
        )
    }

    // MARK: - 触觉与音效反馈

    public func ensureInitialPageOrNavigate(to targetIndex: Int, preferAnimated: Bool = true) {
        guard parentConfig.pages.indices.contains(targetIndex) else { return }
        if activeVC == nil {
            displayPage(at: targetIndex)
        } else if currentDisplayIndex != targetIndex {
            requestNavigation(to: targetIndex, animated: preferAnimated)
        }
    }

    private func playPageFeedback() {
        feedbackGenerator.impactOccurred()
        if parentConfig.soundEnabled {
            // 系统轻触翻书轻音
            AudioServicesPlaySystemSound(1104)
        }
    }
}
