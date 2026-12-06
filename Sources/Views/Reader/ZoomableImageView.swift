import SwiftUI
import UIKit

// MARK: - 拟真纸张与多层正片叠底漫画展示视图容器
final class ComicContainerImageView: UIImageView {
    /// Layer 1: 真实物理纸张基准底色正片叠底覆盖层 (使漫画纯白线稿与四周留白纸浆底色100%无缝吻合)
    let paperTintOverlayView = UIImageView()
    /// Layer 1.5: 零泛白柔光纸纤维覆盖层 (激活彩漫与中暗调立体质感且绝不泛白)
    let softLightOverlayView = UIImageView()
    /// Layer 2 裁剪容器：严格限定在漫画画面区域内，不溢出到四周留白
    let textureClipContainer = UIView()
    /// Layer 2a: 去色白场校准后的纯白纸张肌理层 (alpha 始终为 1.0，作为 0% 着色基准)
    let neutralTextureOverlayView = UIImageView()
    /// Layer 2b: 真实纸张材质原彩纹理覆盖层 (随 tintOpacity 变化混合，100% 时完全呈现原材质色调)
    let textureOverlayView = UIImageView()
    /// Layer 3 裁剪容器：经典透明底浮雕纸纹的辅助高光层 (overlayBlendMode)，激活凸粒受光面且黑线零泛白
    let highlightClipContainer = UIView()
    let highlightOverlayView = UIImageView()

    /// 沉浸式背景页面边缘柔和黑色投影开关（1:1 对齐可达原版 ShadowableView：black / 0.4 / offset .zero / radius 4pt）
    var showsImmersiveShadow: Bool = false {
        didSet {
            if oldValue != showsImmersiveShadow {
                applyImmersiveShadow()
            }
        }
    }

    override init(image: UIImage?) {
        super.init(image: image)
        setupOverlays()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupOverlays()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupOverlays()
    }

    private func setupOverlays() {
        contentMode = .scaleAspectFit
        backgroundColor = .clear
        clipsToBounds = false

        paperTintOverlayView.clipsToBounds = true
        paperTintOverlayView.isUserInteractionEnabled = false
        paperTintOverlayView.layer.compositingFilter = "multiplyBlendMode"
        paperTintOverlayView.isHidden = true
        addSubview(paperTintOverlayView)

        softLightOverlayView.clipsToBounds = true
        softLightOverlayView.isUserInteractionEnabled = false
        softLightOverlayView.layer.compositingFilter = "softLightBlendMode"
        softLightOverlayView.isHidden = true
        addSubview(softLightOverlayView)

        textureClipContainer.clipsToBounds = true
        textureClipContainer.isUserInteractionEnabled = false
        textureClipContainer.backgroundColor = .clear
        textureClipContainer.layer.compositingFilter = "multiplyBlendMode"
        textureClipContainer.isHidden = true
        addSubview(textureClipContainer)

        neutralTextureOverlayView.contentMode = .scaleAspectFill
        neutralTextureOverlayView.clipsToBounds = true
        neutralTextureOverlayView.isUserInteractionEnabled = false
        neutralTextureOverlayView.isHidden = true
        textureClipContainer.addSubview(neutralTextureOverlayView)

        textureOverlayView.contentMode = .scaleAspectFill
        textureOverlayView.clipsToBounds = true
        textureOverlayView.isUserInteractionEnabled = false
        textureClipContainer.addSubview(textureOverlayView)

        highlightClipContainer.clipsToBounds = true
        highlightClipContainer.isUserInteractionEnabled = false
        highlightClipContainer.backgroundColor = .clear
        highlightClipContainer.layer.compositingFilter = "multiplyBlendMode"
        highlightClipContainer.isHidden = true
        addSubview(highlightClipContainer)

        highlightOverlayView.contentMode = .scaleToFill
        highlightOverlayView.clipsToBounds = true
        highlightOverlayView.isUserInteractionEnabled = false
        highlightOverlayView.layer.magnificationFilter = .nearest
        highlightOverlayView.layer.minificationFilter = .nearest
        highlightClipContainer.addSubview(highlightOverlayView)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateOverlayFrames()
    }

    func updateOverlayFrames() {
        guard let img = image, bounds.width > 0, bounds.height > 0 else {
            applyImmersiveShadow()
            return
        }
        let targetRect = ZoomableImageView.Coordinator.calculateImageAspectFitRect(
            imageSize: img.size,
            bounds: bounds
        )
        paperTintOverlayView.frame = targetRect
        softLightOverlayView.frame = targetRect
        textureClipContainer.frame = targetRect
        highlightClipContainer.frame = targetRect
        // 反向定位使平铺原点对齐整页 (0, 0)，与页面四周留白纸张纹理相位 100% 无缝衔接
        let alignedFrame = CGRect(
            x: -targetRect.minX,
            y: -targetRect.minY,
            width: bounds.width,
            height: bounds.height
        )
        neutralTextureOverlayView.frame = alignedFrame
        textureOverlayView.frame = alignedFrame
        highlightOverlayView.frame = alignedFrame
        applyImmersiveShadow(targetRect: targetRect)
    }

    /// 仅在沉浸模式下沿真实漫画画幅矩形投射 4pt 柔和黑色阴影（显式 shadowPath 零离屏开销）
    func applyImmersiveShadow(targetRect cachedRect: CGRect? = nil) {
        guard showsImmersiveShadow else {
            if layer.shadowOpacity != 0 {
                layer.shadowOpacity = 0
                layer.shadowPath = nil
            }
            return
        }

        let resolvedRect: CGRect
        if let cachedRect {
            resolvedRect = cachedRect
        } else if let img = image, bounds.width > 0, bounds.height > 0 {
            resolvedRect = ZoomableImageView.Coordinator.calculateImageAspectFitRect(
                imageSize: img.size,
                bounds: bounds
            )
        } else {
            resolvedRect = .zero
        }

        guard resolvedRect.width > 0, resolvedRect.height > 0 else {
            if layer.shadowOpacity != 0 {
                layer.shadowOpacity = 0
                layer.shadowPath = nil
            }
            return
        }

        if layer.shadowOpacity == 0 {
            layer.backgroundColor = UIColor.clear.cgColor
            layer.shadowColor = UIColor.black.cgColor
            layer.shadowOpacity = 0.4
            layer.shadowOffset = .zero
            layer.shadowRadius = 4.0
        }
        layer.shadowPath = UIBezierPath(rect: resolvedRect).cgPath
    }
}

/// 基于 UIScrollView 桥接的高性能漫画缩放视图（支持 1x~5x 双指缩放、双击放大、单击切换工具栏，支持物理纸张原生底色与微粒纹理双重正片叠底）
public struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage
    var resetToken: String = ""
    var texture: ReaderTextureType? = nil
    var textureOpacity: Double = 0.4
    var textureTintOpacity: Double = 1.0
    var textureGrainDensity: Double = 1.0
    var applyTextureToImage: Bool = false
    var showsImmersiveShadow: Bool = false
    let onSingleTap: () -> Void
    var onTapLocation: ((CGPoint, Bool) -> Void)? = nil
    var onZoomChanged: ((CGFloat) -> Void)? = nil

    public init(
        image: UIImage,
        resetToken: String = "",
        texture: ReaderTextureType? = nil,
        textureOpacity: Double = 0.4,
        textureTintOpacity: Double = 1.0,
        textureGrainDensity: Double = 1.0,
        applyTextureToImage: Bool = false,
        showsImmersiveShadow: Bool = false,
        onSingleTap: @escaping () -> Void,
        onTapLocation: ((CGPoint, Bool) -> Void)? = nil,
        onZoomChanged: ((CGFloat) -> Void)? = nil
    ) {
        self.image = image
        self.resetToken = resetToken
        self.texture = texture
        self.textureOpacity = textureOpacity
        self.textureTintOpacity = textureTintOpacity
        self.textureGrainDensity = textureGrainDensity
        self.applyTextureToImage = applyTextureToImage
        self.showsImmersiveShadow = showsImmersiveShadow
        self.onSingleTap = onSingleTap
        self.onTapLocation = onTapLocation
        self.onZoomChanged = onZoomChanged
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(onSingleTap: onSingleTap, onTapLocation: onTapLocation, onZoomChanged: onZoomChanged)
    }

    public func makeUIView(context: Context) -> UIScrollView {
        let scrollView = UIScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 5.0
        scrollView.bouncesZoom = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never

        let imageView = ComicContainerImageView(image: image)
        imageView.backgroundColor = .clear
        imageView.frame = scrollView.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        imageView.showsImmersiveShadow = showsImmersiveShadow
        scrollView.addSubview(imageView)

        context.coordinator.imageView = imageView
        context.coordinator.scrollView = scrollView
        context.coordinator.lastResetToken = resetToken

        let doubleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)

        context.coordinator.updateTexture(
            texture: texture,
            opacity: textureOpacity,
            tintOpacity: textureTintOpacity,
            grainDensity: textureGrainDensity,
            applyToImage: applyTextureToImage
        )

        return scrollView
    }

    public func updateUIView(_ uiView: UIScrollView, context: Context) {
        context.coordinator.onSingleTap = onSingleTap
        context.coordinator.onTapLocation = onTapLocation
        context.coordinator.onZoomChanged = onZoomChanged

        let tokenChanged = !resetToken.isEmpty && context.coordinator.lastResetToken != resetToken
        if tokenChanged {
            context.coordinator.lastResetToken = resetToken
            if uiView.zoomScale != 1.0 {
                uiView.setZoomScale(1.0, animated: false)
            }
            if uiView.contentOffset != .zero {
                uiView.contentOffset = .zero
            }
        }

        var imageChanged = false
        if let imageView = context.coordinator.imageView {
            if imageView.image !== image {
                imageView.image = image
                imageChanged = true
                imageView.updateOverlayFrames()
            }
            if uiView.zoomScale == 1.0 && imageView.frame.size != uiView.bounds.size && uiView.bounds.size != .zero {
                imageView.frame = uiView.bounds
                uiView.contentSize = uiView.bounds.size
                imageView.updateOverlayFrames()
            } else if tokenChanged && uiView.bounds.size != .zero {
                imageView.frame = uiView.bounds
                uiView.contentSize = uiView.bounds.size
                imageView.updateOverlayFrames()
            }
            imageView.showsImmersiveShadow = showsImmersiveShadow
        }
        context.coordinator.updateTexture(
            texture: texture,
            opacity: textureOpacity,
            tintOpacity: textureTintOpacity,
            grainDensity: textureGrainDensity,
            applyToImage: applyTextureToImage,
            forceRefresh: imageChanged || tokenChanged
        )
    }

    public final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scrollView: UIScrollView?
        weak var imageView: ComicContainerImageView?
        var onSingleTap: () -> Void
        var onTapLocation: ((CGPoint, Bool) -> Void)?
        var onZoomChanged: ((CGFloat) -> Void)?
        var lastResetToken: String = ""

        private var activeTexture: ReaderTextureType?
        private var activeOpacity: Double = 0.4
        private var activeTintOpacity: Double = -1.0
        private var activeGrainDensity: Double = 1.0
        private var activeApplyToImage: Bool = false
        private var hasAppliedTextureOnce: Bool = false

        init(
            onSingleTap: @escaping () -> Void,
            onTapLocation: ((CGPoint, Bool) -> Void)? = nil,
            onZoomChanged: ((CGFloat) -> Void)?
        ) {
            self.onSingleTap = onSingleTap
            self.onTapLocation = onTapLocation
            self.onZoomChanged = onZoomChanged
        }

        public func updateTexture(
            texture: ReaderTextureType?,
            opacity: Double,
            tintOpacity: Double,
            grainDensity: Double = 1.0,
            applyToImage: Bool,
            forceRefresh: Bool = false
        ) {
            let isUnchanged = hasAppliedTextureOnce
                && !forceRefresh
                && self.activeTexture == texture
                && abs(self.activeOpacity - opacity) < 0.0001
                && abs(self.activeTintOpacity - tintOpacity) < 0.0001
                && abs(self.activeGrainDensity - grainDensity) < 0.0001
                && self.activeApplyToImage == applyToImage
            if isUnchanged {
                return
            }

            self.hasAppliedTextureOnce = true
            self.activeTexture = texture
            self.activeOpacity = opacity
            self.activeTintOpacity = tintOpacity
            self.activeGrainDensity = grainDensity
            self.activeApplyToImage = applyToImage

            guard let imageView else { return }
            imageView.updateOverlayFrames()

            if applyToImage, let texture {
                // 1. 物理纸张基准原生底色正片叠底 (经典（白色）原图本身为纯白纸基，跳过冗余染色层)
                let clampedTint = min(max(tintOpacity, 0.0), 1.0)
                if !texture.usesOriginalAspectFillOverlay && clampedTint > 0.001 {
                    imageView.paperTintOverlayView.isHidden = false
                    imageView.paperTintOverlayView.image = UIImage.solidColorImage(color: texture.basePaperColor)
                    imageView.paperTintOverlayView.alpha = CGFloat(clampedTint)
                } else {
                    imageView.paperTintOverlayView.isHidden = true
                    imageView.paperTintOverlayView.alpha = 0.0
                }

                // 2. 真实物理纸张材质微粒/纹理覆盖 (统一采用稳定可靠的正片叠底 multiplyBlendMode，彻底杜绝失效泛白)
                imageView.softLightOverlayView.isHidden = true

                if let texImg = ReaderTextureCache.shared.textureImage(for: texture, grainDensity: grainDensity) {
                    imageView.textureClipContainer.isHidden = false
                    let currentZoom = scrollView?.zoomScale ?? 1.0

                    if texture.usesFineTilePattern {
                        // 程序化双层细节纸纹 (Mipmap Level 0: 128pt + Level 1: 64pt)：随缩放丝滑交叉淡入，2x 放大还原 1:1 物理像素细腻颗粒
                        let tiled = ReaderTextureCache.shared.tiledTextureImage(for: texture, grainDensity: grainDensity) ?? texImg

                        imageView.neutralTextureOverlayView.isHidden = true
                        imageView.neutralTextureOverlayView.image = nil
                        imageView.neutralTextureOverlayView.backgroundColor = .clear

                        imageView.textureOverlayView.isHidden = false
                        imageView.textureOverlayView.backgroundColor = .clear
                        imageView.textureOverlayView.contentMode = .scaleToFill
                        imageView.textureOverlayView.layer.magnificationFilter = .nearest
                        imageView.textureOverlayView.layer.minificationFilter = .nearest
                        imageView.textureOverlayView.image = tiled
                        imageView.textureOverlayView.alpha = 1.0

                        // 同步微观层纹理（若颗粒密度变化则更新），并按当前缩放倍率应用双层 Mipmap 权重
                        if currentZoom > 1.08 {
                            imageView.highlightOverlayView.image = ReaderTextureCache.shared.tiledFineDetailTextureImage(
                                for: texture,
                                grainDensity: grainDensity
                            )
                        } else {
                            imageView.highlightOverlayView.image = nil
                        }
                        updateZoomMipmapBlend(zoomScale: currentZoom)
                    } else if texture.usesOriginalAspectFillOverlay {
                        // 1:1 复刻原版可达经典（白色）：3456×5184 原图无损直出 + scaleAspectFill + 外层单层 multiplyBlendMode
                        // 借助 alignedFrame 与四周留白 PaperTextureOverlayView 相位 100% 严丝合缝对齐
                        imageView.neutralTextureOverlayView.isHidden = true
                        imageView.neutralTextureOverlayView.image = nil
                        imageView.neutralTextureOverlayView.backgroundColor = .clear

                        imageView.textureOverlayView.isHidden = false
                        imageView.textureOverlayView.backgroundColor = .clear
                        imageView.textureOverlayView.contentMode = .scaleAspectFill
                        imageView.textureOverlayView.layer.magnificationFilter = .linear
                        imageView.textureOverlayView.layer.minificationFilter = .linear
                        imageView.textureOverlayView.image = texImg
                        imageView.textureOverlayView.alpha = 1.0

                        imageView.highlightOverlayView.image = nil
                        updateZoomMipmapBlend(zoomScale: currentZoom)
                    } else {
                        imageView.neutralTextureOverlayView.backgroundColor = .clear
                        imageView.neutralTextureOverlayView.layer.magnificationFilter = .linear
                        imageView.neutralTextureOverlayView.layer.minificationFilter = .linear
                        imageView.textureOverlayView.backgroundColor = .clear
                        imageView.textureOverlayView.contentMode = .scaleToFill
                        imageView.textureOverlayView.layer.magnificationFilter = .linear
                        imageView.textureOverlayView.layer.minificationFilter = .linear

                        imageView.highlightOverlayView.layer.magnificationFilter = .linear
                        imageView.highlightOverlayView.layer.minificationFilter = .linear
                        if currentZoom > 1.08 {
                            imageView.highlightOverlayView.image = ReaderTextureCache.shared.tiledFineDetailTextureImage(
                                for: texture,
                                grainDensity: grainDensity
                            )
                        } else {
                            imageView.highlightOverlayView.image = nil
                        }

                        let neutralTiled = clampedTint < 0.999 ? ReaderTextureCache.shared.tiledNeutralTextureImage(for: texture) : nil
                        if let neutralTiled, clampedTint < 0.999 {
                            imageView.neutralTextureOverlayView.isHidden = false
                            imageView.neutralTextureOverlayView.contentMode = .scaleToFill
                            imageView.neutralTextureOverlayView.image = neutralTiled
                            imageView.neutralTextureOverlayView.alpha = 1.0
                        } else {
                            imageView.neutralTextureOverlayView.isHidden = true
                            imageView.neutralTextureOverlayView.image = nil
                        }

                        let tiled = ReaderTextureCache.shared.tiledTextureImage(for: texture, grainDensity: grainDensity)
                        if clampedTint > 0.001 || neutralTiled == nil, let tiled {
                            imageView.textureOverlayView.isHidden = false
                            imageView.textureOverlayView.contentMode = .scaleToFill
                            imageView.textureOverlayView.image = tiled
                            imageView.textureOverlayView.alpha = (neutralTiled == nil) ? 1.0 : CGFloat(clampedTint)
                        } else {
                            imageView.textureOverlayView.isHidden = true
                            imageView.textureOverlayView.alpha = 0.0
                        }
                        updateZoomMipmapBlend(zoomScale: currentZoom)
                    }
                } else {
                    imageView.textureClipContainer.isHidden = true
                    imageView.highlightClipContainer.isHidden = true
                }
            } else {
                imageView.paperTintOverlayView.isHidden = true
                imageView.softLightOverlayView.isHidden = true
                imageView.textureClipContainer.isHidden = true
                imageView.neutralTextureOverlayView.isHidden = true
                imageView.highlightClipContainer.isHidden = true
            }
        }

        public static func calculateImageAspectFitRect(imageSize: CGSize, bounds: CGRect) -> CGRect {
            guard imageSize.width > 0, imageSize.height > 0, bounds.width > 0, bounds.height > 0 else {
                return bounds
            }
            let imageRatio = imageSize.width / imageSize.height
            let viewRatio = bounds.width / bounds.height
            if imageRatio > viewRatio {
                let h = bounds.width / imageRatio
                return CGRect(x: 0, y: (bounds.height - h) * 0.5, width: bounds.width, height: h)
            } else {
                let w = bounds.height * imageRatio
                return CGRect(x: (bounds.width - w) * 0.5, y: 0, width: w, height: bounds.height)
            }
        }

        private func updateZoomMipmapBlend(zoomScale: CGFloat) {
            guard let imageView, activeApplyToImage, let texture = activeTexture else {
                return
            }
            let mip = ReaderTextureCache.zoomMipmapOpacities(
                for: texture,
                baseOpacity: activeOpacity,
                zoomScale: zoomScale
            )
            imageView.textureClipContainer.alpha = CGFloat(mip.coarse)

            if mip.fine > 0.005 {
                if imageView.highlightOverlayView.image == nil {
                    imageView.highlightOverlayView.image = ReaderTextureCache.shared.tiledFineDetailTextureImage(
                        for: texture,
                        grainDensity: activeGrainDensity
                    )
                }
                let filter: CALayerContentsFilter = texture.usesFineTilePattern ? .nearest : .linear
                imageView.highlightOverlayView.layer.magnificationFilter = filter
                imageView.highlightOverlayView.layer.minificationFilter = filter
                imageView.highlightClipContainer.isHidden = false
                imageView.highlightClipContainer.alpha = CGFloat(mip.fine)
            } else {
                imageView.highlightClipContainer.isHidden = true
                imageView.highlightClipContainer.alpha = 0.0
            }
        }

        public func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        public func scrollViewDidZoom(_ scrollView: UIScrollView) {
            guard let imageView else { return }
            let offsetX = max((scrollView.bounds.width - imageView.frame.width) * 0.5, 0)
            let offsetY = max((scrollView.bounds.height - imageView.frame.height) * 0.5, 0)
            imageView.center = CGPoint(
                x: scrollView.contentSize.width * 0.5 + offsetX,
                y: scrollView.contentSize.height * 0.5 + offsetY
            )
            updateZoomMipmapBlend(zoomScale: scrollView.zoomScale)
            onZoomChanged?(scrollView.zoomScale)
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            if let onTapLocation {
                let bounds = scrollView?.bounds ?? UIScreen.main.bounds
                let width = max(bounds.width, 1)
                let height = max(bounds.height, 1)
                let loc = gesture.location(in: scrollView)
                let normalizedX = min(max((loc.x - bounds.origin.x) / width, 0), 1)
                let normalizedY = min(max((loc.y - bounds.origin.y) / height, 0), 1)
                let isZoomed = (scrollView?.zoomScale ?? 1.0) > 1.05
                onTapLocation(CGPoint(x: normalizedX, y: normalizedY), isZoomed)
            } else {
                onSingleTap()
            }
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
                onZoomChanged?(1.0)
            } else {
                let point = gesture.location(in: imageView)
                let zoomScale: CGFloat = 2.6
                let w = scrollView.bounds.width / zoomScale
                let h = scrollView.bounds.height / zoomScale
                let rect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
                scrollView.zoom(to: rect, animated: true)
                onZoomChanged?(zoomScale)
            }
        }
    }
}

// MARK: - 极轻量纯色位图内存缓存器
private extension UIImage {
    static var solidCache = [UInt32: UIImage]()
    static let solidLock = NSLock()

    static func solidColorImage(color: UIColor) -> UIImage {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let key = (UInt32(r * 255) << 24) | (UInt32(g * 255) << 16) | (UInt32(b * 255) << 8) | UInt32(a * 255)

        solidLock.lock()
        if let hit = solidCache[key] {
            solidLock.unlock()
            return hit
        }
        solidLock.unlock()

        let size = CGSize(width: 4, height: 4)
        let renderer = UIGraphicsImageRenderer(size: size)
        let generated = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }

        solidLock.lock()
        solidCache[key] = generated
        solidLock.unlock()
        return generated
    }
}

/// 统一的分屏对比分割线与磨砂玻璃圆形拖拽手柄（供阅读器对比模式与超分预览共同复用）
public struct SplitCompareDividerOverlay: View {
    public let dividerX: CGFloat
    public let containerHeight: CGFloat
    public var isDragging: Bool = false

    public init(dividerX: CGFloat, containerHeight: CGFloat, isDragging: Bool = false) {
        self.dividerX = dividerX
        self.containerHeight = containerHeight
        self.isDragging = isDragging
    }

    public var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.white)
                .frame(width: isDragging ? 2.5 : 2, height: containerHeight)
                .shadow(color: .black.opacity(0.6), radius: 2)
                .position(x: dividerX, y: containerHeight / 2)

            Circle()
                .fill(.ultraThinMaterial)
                .overlay(
                    Image(systemName: "arrow.left.and.right")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                )
                .overlay(
                    Circle().stroke(Color.white, lineWidth: isDragging ? 2 : 1.5)
                )
                .frame(width: 36, height: 36)
                .scaleEffect(isDragging ? 1.12 : 1.0)
                .animation(.easeOut(duration: 0.14), value: isDragging)
                .position(x: dividerX, y: containerHeight / 2)
        }
        .allowsHitTesting(false)
    }
}

/// 统一的分屏对比左右角标行（原图 1x vs 引擎与真实倍率 Nx）
public struct SplitCompareBadgesRow: View {
    public let engineLabel: String
    public let scaleFactor: Int

    public init(engineLabel: String, scaleFactor: Int = 2) {
        self.engineLabel = engineLabel
        self.scaleFactor = max(1, scaleFactor)
    }

    public var body: some View {
        HStack {
            Text("原图 1x")
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.black.opacity(0.65), in: Capsule())
            Spacer()
            Text("\(engineLabel) \(scaleFactor)x")
                .font(.caption2.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.accentColor.opacity(0.85), in: Capsule())
        }
        .allowsHitTesting(false)
    }
}

/// 原图 vs 超分 实时分屏拖动对比视图（支持未放大全屏拖线、放大后热区拖线 + 画面自由平移 + 双击缩放复位）
public struct SplitCompareView: View {
    private enum DragMode {
        case divider
        case pan
    }

    let originalImage: UIImage
    let enhancedImage: UIImage
    let engineLabel: String
    let scaleFactor: Int
    var onSingleTap: (() -> Void)? = nil
    var onExitCompare: (() -> Void)? = nil

    @State private var splitRatio: CGFloat = 0.5
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var lastPanOffset: CGSize = .zero
    @State private var activeDragMode: DragMode? = nil
    @State private var dragStartDividerX: CGFloat = 0
    @State private var isPinching: Bool = false

    public init(
        originalImage: UIImage,
        enhancedImage: UIImage,
        engineLabel: String,
        scaleFactor: Int = 2,
        onSingleTap: (() -> Void)? = nil,
        onExitCompare: (() -> Void)? = nil
    ) {
        self.originalImage = originalImage
        self.enhancedImage = enhancedImage
        self.engineLabel = engineLabel
        self.scaleFactor = max(1, scaleFactor)
        self.onSingleTap = onSingleTap
        self.onExitCompare = onExitCompare
    }

    private func clampedOffset(
        _ proposed: CGSize,
        scale: CGFloat,
        containerSize: CGSize
    ) -> CGSize {
        guard scale > 1.001, containerSize.width > 0, containerSize.height > 0 else {
            return .zero
        }
        let fitted = ZoomableImageView.Coordinator.calculateImageAspectFitRect(
            imageSize: originalImage.size,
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
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let height = max(geo.size.height, 1)
            let dividerX = max(24, min(width - 24, width * splitRatio))
            let effectiveOffset = clampedOffset(panOffset, scale: zoomScale, containerSize: geo.size)
            let isDraggingDivider = (activeDragMode == .divider)

            ZStack {
                // 右侧底层：超分后图像
                Image(uiImage: enhancedImage)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(zoomScale)
                    .offset(effectiveOffset)
                    .frame(width: width, height: height)
                    .clipped()

                // 左侧裁剪层：原始图像（与超分图共享完全一致的缩放与偏移，分割线锚定视口）
                Image(uiImage: originalImage)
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

                // 分割线与手柄
                SplitCompareDividerOverlay(
                    dividerX: dividerX,
                    containerHeight: height,
                    isDragging: isDraggingDivider
                )

                // 左右角标与常驻退出按钮
                VStack {
                    if let onExitCompare {
                        HStack {
                            Spacer()
                            Button {
                                onExitCompare()
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "xmark")
                                        .font(.caption.bold())
                                    Text("退出对比")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(.ultraThinMaterial, in: Capsule())
                                .overlay(Capsule().stroke(Color.white.opacity(0.3), lineWidth: 1))
                                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                            }
                            .padding(.trailing, 16)
                            .padding(.top, 56)
                        }
                    }

                    Spacer()
                    SplitCompareBadgesRow(
                        engineLabel: engineLabel,
                        scaleFactor: scaleFactor
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 96)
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
                onSingleTap?()
            }
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        guard !isPinching else { return }
                        if activeDragMode == nil {
                            let startX = value.startLocation.x
                            let startY = value.startLocation.y
                            let handleDistance = hypot(startX - dividerX, startY - height / 2)
                            let hitDivider = abs(startX - dividerX) <= 30 || handleDistance <= 40

                            if zoomScale > 1.01 && !hitDivider {
                                activeDragMode = .pan
                                lastPanOffset = effectiveOffset
                            } else {
                                activeDragMode = .divider
                                dragStartDividerX = dividerX
                                if hitDivider {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.55)
                                }
                            }
                        }

                        switch activeDragMode {
                        case .divider:
                            let newX = dragStartDividerX + value.translation.width
                            splitRatio = max(0.05, min(0.95, newX / width))
                        case .pan:
                            let proposed = CGSize(
                                width: lastPanOffset.width + value.translation.width,
                                height: lastPanOffset.height + value.translation.height
                            )
                            panOffset = clampedOffset(proposed, scale: zoomScale, containerSize: geo.size)
                        case .none:
                            break
                        }
                    }
                    .onEnded { _ in
                        if activeDragMode == .pan {
                            let settled = clampedOffset(panOffset, scale: zoomScale, containerSize: geo.size)
                            panOffset = settled
                            lastPanOffset = settled
                        }
                        activeDragMode = nil
                    }
            )
            .simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        if !isPinching {
                            isPinching = true
                            activeDragMode = nil
                            lastPanOffset = effectiveOffset
                        }
                        let newScale = max(1.0, min(4.0, lastZoomScale * value))
                        let ratio = newScale / max(lastZoomScale, 1.0)
                        let scaledOffset = CGSize(
                            width: lastPanOffset.width * ratio,
                            height: lastPanOffset.height * ratio
                        )
                        zoomScale = newScale
                        panOffset = clampedOffset(scaledOffset, scale: newScale, containerSize: geo.size)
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
                            let settled = clampedOffset(panOffset, scale: zoomScale, containerSize: geo.size)
                            panOffset = settled
                            lastPanOffset = settled
                        }
                    }
            )
        }
    }
}
