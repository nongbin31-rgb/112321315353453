import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 全局视觉主题环境键

private struct AppVisualThemeEnvironmentKey: EnvironmentKey {
    static let defaultValue: AppVisualTheme = .archive
}

private struct AppGlassBlurEnvironmentKey: EnvironmentKey {
    static let defaultValue: Double = 8.0
}

private struct AppGlassOpacityEnvironmentKey: EnvironmentKey {
    static let defaultValue: Double = 0.87
}

/// 全局玻璃外观实时观察枢纽（确保 TabView 多标签、NavigationStack 推入页与 Sheet 弹窗均能零延迟同步模糊度与不透明度）
@MainActor
public final class AppGlassAppearance: ObservableObject {
    public static let shared = AppGlassAppearance()

    @Published public var blurRadius: Double = 8.0
    @Published public var glassOpacity: Double = 0.87

    private init() {}

    public func sync(blurRadius: Double, glassOpacity: Double) {
        let clampedBlur = min(max(blurRadius, 0.0), 24.0)
        let clampedOpacity = min(max(glassOpacity, 0.0), 1.0)
        if abs(self.blurRadius - clampedBlur) > 0.0001 {
            self.blurRadius = clampedBlur
        }
        if abs(self.glassOpacity - clampedOpacity) > 0.0001 {
            self.glassOpacity = clampedOpacity
        }
    }
}

public extension EnvironmentValues {
    var appVisualTheme: AppVisualTheme {
        get { self[AppVisualThemeEnvironmentKey.self] }
        set { self[AppVisualThemeEnvironmentKey.self] = newValue }
    }

    var appGlassBlur: Double {
        get { self[AppGlassBlurEnvironmentKey.self] }
        set { self[AppGlassBlurEnvironmentKey.self] = newValue }
    }

    var appGlassOpacity: Double {
        get { self[AppGlassOpacityEnvironmentKey.self] }
        set { self[AppGlassOpacityEnvironmentKey.self] = newValue }
    }
}

// MARK: - 纸墨档案 (Archive Design) 与系统原生双模调色板

public enum AppTheme {
    /// 与 AppStore.appVisualTheme 实时保持同步，供非环境上下文与 UIKit 外观直接读取
    public static var current: AppVisualTheme = .archive

    #if canImport(UIKit)
    private static func dynamicUIColor(lightHex: UInt32, darkHex: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> UIColor {
        UIColor { traits in
            let hex = (traits.userInterfaceStyle == .dark) ? darkHex : lightHex
            let alpha = (traits.userInterfaceStyle == .dark) ? darkAlpha : lightAlpha
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: alpha)
        }
    }

    // Wenku8 ArchiveDesign 原色动态 UIColor 定义
    public static let archiveCanvasUIColor = dynamicUIColor(lightHex: 0xF4F3EF, darkHex: 0x191919)
    public static let archivePageStartUIColor = dynamicUIColor(lightHex: 0xFDFCFA, darkHex: 0x191919)
    public static let archivePageEndUIColor = dynamicUIColor(lightHex: 0xF4F3EF, darkHex: 0x242424)
    public static let archiveSurfaceUIColor = dynamicUIColor(lightHex: 0xFDFCFA, darkHex: 0x242424)
    public static let archiveSurfaceSubtleUIColor = dynamicUIColor(lightHex: 0xEAE9E3, darkHex: 0x2D2D2D)
    public static let archiveSurfaceHighUIColor = dynamicUIColor(lightHex: 0xEFEFE9, darkHex: 0x333333)
    public static let archiveMilkUIColor = dynamicUIColor(lightHex: 0xFEFDF8, darkHex: 0xF6F6F6)
    public static let archiveInkUIColor = dynamicUIColor(lightHex: 0x181818, darkHex: 0xF2F2F2)
    public static let archiveMutedUIColor = dynamicUIColor(lightHex: 0x646B62, darkHex: 0xB7B7B7)
    public static let archiveHairlineUIColor = dynamicUIColor(lightHex: 0xD8DBD5, darkHex: 0x3C3C3C)
    public static let archiveAccentUIColor = dynamicUIColor(lightHex: 0x181818, darkHex: 0xEFECE6)
    public static let archiveOnAccentUIColor = dynamicUIColor(lightHex: 0xFDFCFA, darkHex: 0x181818)
    public static let archiveAccentSoftUIColor = dynamicUIColor(lightHex: 0x181818, darkHex: 0xF2F2F2, lightAlpha: 0.08, darkAlpha: 0.13)
    /// 开关/滑块激活石墨灰（对应 Wenku8 AppTonalColors.active 中性混色）
    public static let archiveControlActiveUIColor = dynamicUIColor(lightHex: 0x525550, darkHex: 0x8E8E8E)
    #endif

    public static func palette(for theme: AppVisualTheme) -> AppThemePalette {
        AppThemePalette(theme: theme)
    }

    /// 照搬 Wenku8_Flutter ArchiveDesign.glassTint 公式：
    /// - 浅色模式固定暖奶白 `milk (#FEFDF8)`
    /// - 深色模式按 `opacity` 在 `darkMilk (#F6F6F6)` 与 `darkSurface (#242424)` 之间线性插值，确保高不透明度下白色图标依然醒目
    public static func glassTintColor(for colorScheme: ColorScheme, opacity: Double) -> Color {
        let clamped = min(max(opacity, 0.0), 1.0)
        if colorScheme == .dark {
            let r = (0xF6 as Double + (0x24 - 0xF6) * clamped) / 255.0
            let g = (0xF6 as Double + (0x24 - 0xF6) * clamped) / 255.0
            let b = (0xF6 as Double + (0x24 - 0xF6) * clamped) / 255.0
            return Color(red: r, green: g, blue: b)
        }
        return Color(red: 0xFE / 255.0, green: 0xFD / 255.0, blue: 0xF8 / 255.0)
    }

    #if canImport(UIKit)
    /// 同步 UIKit 全局导航栏、标签栏、列表与窗口着色，确保系统原生控件也融入纸墨档案风格
    @MainActor
    public static func applyGlobalUIKitAppearance(theme: AppVisualTheme, interfaceStyle: UIUserInterfaceStyle) {
        current = theme

        // 1. UINavigationBar 外观（仅在非 iOS 26 Liquid Glass 或兼容模式下覆写，避免在 iOS 26 退回旧版实心横条导航栏）
        if !AppDesignStyle.usesLiquidGlass {
            let navAppearance = UINavigationBarAppearance()
            if theme.isArchive {
                navAppearance.configureWithTransparentBackground()
                navAppearance.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterial)
                navAppearance.backgroundColor = dynamicUIColor(lightHex: 0xFDFCFA, darkHex: 0x191919, lightAlpha: 0.84, darkAlpha: 0.84)
                navAppearance.shadowColor = archiveHairlineUIColor
                navAppearance.titleTextAttributes = [.foregroundColor: archiveInkUIColor]
                navAppearance.largeTitleTextAttributes = [.foregroundColor: archiveInkUIColor]
            } else {
                navAppearance.configureWithDefaultBackground()
            }
            UINavigationBar.appearance().standardAppearance = navAppearance
            UINavigationBar.appearance().compactAppearance = navAppearance
            if theme.isArchive {
                let scrollEdgeNav = UINavigationBarAppearance()
                scrollEdgeNav.configureWithTransparentBackground()
                scrollEdgeNav.shadowColor = .clear
                scrollEdgeNav.titleTextAttributes = [.foregroundColor: archiveInkUIColor]
                scrollEdgeNav.largeTitleTextAttributes = [.foregroundColor: archiveInkUIColor]
                UINavigationBar.appearance().scrollEdgeAppearance = scrollEdgeNav
            } else {
                UINavigationBar.appearance().scrollEdgeAppearance = nil
            }
        }

        // 2. UITabBar 外观（仅在非 iOS 26 Liquid Glass 原生悬浮栏或兼容模式下微调底色与墨色图标）
        if !AppDesignStyle.usesLiquidGlass {
            let tabAppearance = UITabBarAppearance()
            if theme.isArchive {
                tabAppearance.configureWithTransparentBackground()
                tabAppearance.backgroundEffect = UIBlurEffect(style: .systemThinMaterial)
                tabAppearance.backgroundColor = dynamicUIColor(lightHex: 0xFDFCFA, darkHex: 0x1E1E1E, lightAlpha: 0.88, darkAlpha: 0.90)
                tabAppearance.shadowColor = archiveHairlineUIColor
            } else {
                tabAppearance.configureWithDefaultBackground()
            }
            UITabBar.appearance().standardAppearance = tabAppearance
            if #available(iOS 15.0, *) {
                UITabBar.appearance().scrollEdgeAppearance = tabAppearance
            }
        }

        // 3. Switch 开关激活轨颜色
        UISwitch.appearance().onTintColor = theme.isArchive ? archiveControlActiveUIColor : nil

        // 4. 刷新所有活动窗口的 InterfaceStyle、TintColor 与已挂载的导航栏/标签栏实例
        let windowTint: UIColor? = theme.isArchive ? archiveInkUIColor : nil
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if window.overrideUserInterfaceStyle != interfaceStyle {
                    window.overrideUserInterfaceStyle = interfaceStyle
                }
                window.tintColor = windowTint
                refreshAppearanceRecursively(in: window)
            }
        }
    }

    @MainActor
    private static func refreshAppearanceRecursively(in view: UIView) {
        if let navBar = view as? UINavigationBar, !AppDesignStyle.usesLiquidGlass {
            navBar.standardAppearance = UINavigationBar.appearance().standardAppearance
            navBar.compactAppearance = UINavigationBar.appearance().compactAppearance
            navBar.scrollEdgeAppearance = UINavigationBar.appearance().scrollEdgeAppearance
            navBar.setNeedsLayout()
        } else if let tabBar = view as? UITabBar, !AppDesignStyle.usesLiquidGlass {
            tabBar.standardAppearance = UITabBar.appearance().standardAppearance
            if #available(iOS 15.0, *) {
                tabBar.scrollEdgeAppearance = UITabBar.appearance().scrollEdgeAppearance
            }
            tabBar.setNeedsLayout()
        }
        for subview in view.subviews {
            refreshAppearanceRecursively(in: subview)
        }
    }
    #endif
}

/// 面向 SwiftUI 视图的语义化色彩与几何圆角令牌
public struct AppThemePalette {
    public let theme: AppVisualTheme

    public init(theme: AppVisualTheme) {
        self.theme = theme
    }

    public var isArchive: Bool { theme.isArchive }

    // MARK: 语义颜色

    public var canvas: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archiveCanvasUIColor) : Color(uiColor: .systemGroupedBackground)
        #else
        return Color.gray.opacity(0.1)
        #endif
    }

    public var pageStart: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archivePageStartUIColor) : Color(uiColor: .systemGroupedBackground)
        #else
        return canvas
        #endif
    }

    public var pageEnd: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archivePageEndUIColor) : Color(uiColor: .systemGroupedBackground)
        #else
        return canvas
        #endif
    }

    public var surface: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archiveSurfaceUIColor) : Color(uiColor: .secondarySystemGroupedBackground)
        #else
        return Color.white
        #endif
    }

    public var surfaceSubtle: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archiveSurfaceSubtleUIColor) : Color(uiColor: .secondarySystemFill)
        #else
        return Color.gray.opacity(0.15)
        #endif
    }

    public var surfaceTertiary: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archiveSurfaceHighUIColor) : Color(uiColor: .tertiarySystemFill)
        #else
        return Color.gray.opacity(0.1)
        #endif
    }

    public var milk: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archiveMilkUIColor) : Color(uiColor: .systemBackground)
        #else
        return Color.white
        #endif
    }

    public var ink: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archiveInkUIColor) : Color.primary
        #else
        return Color.primary
        #endif
    }

    public var muted: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archiveMutedUIColor) : Color.secondary
        #else
        return Color.secondary
        #endif
    }

    public var hairline: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archiveHairlineUIColor) : Color(uiColor: .separator)
        #else
        return Color.gray.opacity(0.25)
        #endif
    }

    /// 强调主色（纸墨模式下为墨黑 / 暖白，系统模式下为系统蓝）
    public var accent: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archiveAccentUIColor) : Color.accentColor
        #else
        return Color.accentColor
        #endif
    }

    /// 强调主色填充块上的反差前景色（避免深色模式下柔白填充配白字）
    public var onAccent: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archiveOnAccentUIColor) : Color.white
        #else
        return Color.white
        #endif
    }

    /// 强调主色的低饱和浅底（用于圆图标底、微胶囊底）
    public var accentSoft: Color {
        #if canImport(UIKit)
        return isArchive ? Color(uiColor: AppTheme.archiveAccentSoftUIColor) : Color.accentColor.opacity(0.12)
        #else
        return Color.accentColor.opacity(0.12)
        #endif
    }

    // MARK: 几何圆角令牌（复刻 ArchiveDesign.panelRadius = 4 / coverRadius = 3）

    public var panelRadius: CGFloat {
        isArchive ? 4.5 : 12.0
    }

    public func resolvedPanelRadius(defaultRadius: CGFloat = 12) -> CGFloat {
        isArchive ? 4.5 : defaultRadius
    }

    public var coverRadius: CGFloat {
        isArchive ? 3.5 : 10.0
    }

    public func resolvedCoverRadius(defaultRadius: CGFloat = 10) -> CGFloat {
        isArchive ? 3.5 : defaultRadius
    }

    public var searchRadius: CGFloat {
        isArchive ? 4.5 : 12.0
    }

    public var chipRadius: CGFloat {
        isArchive ? 4.0 : 999.0
    }
}

// MARK: - 纸墨档案几何装饰组件 (ArchiveBackdrop / Masthead / Section / Registration)

/// 复刻 Wenku8_Flutter 的 Atmosphere + ArchiveBackdrop：
/// - 底层铺设左上至右下的微弱暖纸线性渐变
/// - 顶部 240pt 区域绘制两块错位半透明折页薄膜 + 48x48pt 工程细网格 + 左右印前十字准星
/// - 在「系统原生」主题下自动退化为标准系统背景色，零额外绘制开销
public struct ArchivePageBackground: View {
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme
    public var showHeaderDiagram: Bool

    public init(showHeaderDiagram: Bool = true) {
        self.showHeaderDiagram = showHeaderDiagram
    }

    public var body: some View {
        let palette = AppTheme.palette(for: visualTheme)
        if palette.isArchive {
            ZStack(alignment: .top) {
                LinearGradient(
                    colors: [palette.pageStart, palette.pageEnd],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if showHeaderDiagram {
                    ArchiveBackdropDiagram(isDark: colorScheme == .dark)
                        .frame(maxWidth: .infinity)
                        .frame(height: 280)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .ignoresSafeArea()
        } else {
            palette.canvas
                .ignoresSafeArea()
        }
    }
}

/// 顶部印前工程网格与折页薄片绘制器（纯 SwiftUI Canvas，无贴图，无定时器）
private struct ArchiveBackdropDiagram: View {
    let isDark: Bool

    var body: some View {
        GeometryReader { proxy in
            let topInset = proxy.safeAreaInsets.top
            Canvas { context, size in
                let top = max(topInset, 20)
                let bottom = min(size.height, top + 240)
                guard size.width > 60, bottom > top else { return }

                let milkColor = isDark
                    ? Color(red: 0.965, green: 0.965, blue: 0.965)
                    : Color(red: 0.996, green: 0.992, blue: 0.973)
                let inkColor = isDark
                    ? Color(red: 0.949, green: 0.949, blue: 0.949)
                    : Color(red: 0.094, green: 0.094, blue: 0.094)

                // 1. 右上角第一层错位档案折页薄片
                var film1 = Path()
                film1.move(to: CGPoint(x: size.width * 0.42, y: 0))
                film1.addLine(to: CGPoint(x: size.width, y: 0))
                film1.addLine(to: CGPoint(x: size.width, y: bottom * 0.82))
                film1.addLine(to: CGPoint(x: size.width * 0.78, y: bottom * 0.82))
                film1.closeSubpath()
                context.fill(film1, with: .color(milkColor.opacity(isDark ? 0.022 : 0.46)))

                // 2. 右上角第二层叠合薄片
                var film2 = Path()
                film2.move(to: CGPoint(x: size.width * 0.60, y: top + 14))
                film2.addLine(to: CGPoint(x: size.width, y: top + 14))
                film2.addLine(to: CGPoint(x: size.width, y: bottom))
                film2.addLine(to: CGPoint(x: size.width * 0.91, y: bottom))
                film2.closeSubpath()
                context.fill(film2, with: .color(milkColor.opacity(isDark ? 0.015 : 0.30)))

                // 3. 48x48pt 印前细网格（4.5% 透明度，0.5pt 线宽）
                var grid = Path()
                var x: CGFloat = 24
                while x < size.width {
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: bottom))
                    x += 48
                }
                var y: CGFloat = top + 4
                while y < bottom {
                    grid.move(to: CGPoint(x: 24, y: y))
                    grid.addLine(to: CGPoint(x: size.width - 24, y: y))
                    y += 48
                }
                context.stroke(grid, with: .color(inkColor.opacity(0.045)), lineWidth: 0.5)

                // 4. 左右边距对位十字准星（15% 透明度）
                var cross = Path()
                let crossY = top + 58
                for crossX in [CGFloat(24), size.width - 24] {
                    cross.move(to: CGPoint(x: crossX - 3.5, y: crossY))
                    cross.addLine(to: CGPoint(x: crossX + 3.5, y: crossY))
                    cross.move(to: CGPoint(x: crossX, y: crossY - 3.5))
                    cross.addLine(to: CGPoint(x: crossX, y: crossY + 3.5))
                }
                context.stroke(cross, with: .color(inkColor.opacity(0.16)), lineWidth: 0.65)
            }
        }
    }
}

/// 等宽归档编号标签（复刻 ArchiveCode，如 "01 / SHELF ARCHIVE" 或 "WK-00128"）
public struct ArchiveCodeLabel: View {
    @Environment(\.appVisualTheme) private var visualTheme
    public let code: String
    public var inverse: Bool = false

    public init(_ code: String, inverse: Bool = false) {
        self.code = code
        self.inverse = inverse
    }

    public var body: some View {
        let palette = AppTheme.palette(for: visualTheme)
        if palette.isArchive {
            if inverse {
                Text(code)
                    .kerning(1.0)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundColor(palette.onAccent)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(palette.accent)
                    .accessibilityHidden(true)
            } else {
                Text(code)
                    .kerning(1.0)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundColor(palette.muted)
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// 顶栏主标题组件（在纸墨档案模式下呈现紧凑大标题 + 底部等宽索引编号；吸顶收起态仅保留干净大标题）
public struct ArchiveMastheadTitle: View {
    @Environment(\.appVisualTheme) private var visualTheme
    public let title: String
    public let code: String
    public var badgeText: String?
    public var isCollapsedCompact: Bool

    public init(
        title: String,
        code: String,
        badgeText: String? = nil,
        isCollapsedCompact: Bool = false
    ) {
        self.title = title
        self.code = code
        self.badgeText = badgeText
        self.isCollapsedCompact = isCollapsedCompact
    }

    public var body: some View {
        let palette = AppTheme.palette(for: visualTheme)

        if palette.isArchive {
            VStack(alignment: .leading, spacing: isCollapsedCompact ? 0 : 2.5) {
                HStack(alignment: .center, spacing: 8) {
                    Text(title)
                        .kerning(-0.5)
                        .font(.system(size: 25, weight: .heavy))
                        .foregroundColor(palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.68)

                    if !isCollapsedCompact, let badgeText, !badgeText.isEmpty {
                        Text(badgeText)
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(palette.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .themeChipBackground(isSelected: false)
                            .transition(.opacity.combined(with: .scale(scale: 0.92)))
                    }
                }

                if !isCollapsedCompact {
                    ArchiveCodeLabel(code)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .frame(minHeight: 40, alignment: .leading)
        } else {
            HStack(alignment: .center, spacing: 8) {
                Text(title)
                    .font(isCollapsedCompact ? .system(size: 26, weight: .bold) : .largeTitle.bold())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)

                if !isCollapsedCompact, let badgeText, !badgeText.isEmpty {
                    Text(badgeText)
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .themeChipBackground(isSelected: false)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .frame(minHeight: 40, alignment: .leading)
        }
    }
}

/// 分区标题组件（复刻 ArchiveSection：顶部 [编号 + 0.6pt 细线 + 3x3 墨点]，下方粗体分区名）
public struct ArchiveSectionRuleHeader: View {
    @Environment(\.appVisualTheme) private var visualTheme
    public let title: String
    public let code: String

    public init(title: String, code: String) {
        self.title = title
        self.code = code
    }

    public var body: some View {
        let palette = AppTheme.palette(for: visualTheme)
        if palette.isArchive {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    ArchiveCodeLabel(code)

                    Rectangle()
                        .fill(palette.hairline)
                        .frame(height: 0.7)

                    Rectangle()
                        .fill(palette.ink)
                        .frame(width: 3, height: 3)
                }
                .accessibilityHidden(true)

                Text(title)
                    .kerning(-0.2)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(palette.ink)
            }
        } else {
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
        }
    }
}

/// 四角印前对位裁切线装饰（复刻 ArchiveRegistration，用于书籍主封面等重点视觉锚点）
public struct ArchiveRegistrationCorners: ViewModifier {
    @Environment(\.appVisualTheme) private var visualTheme
    public var inset: CGFloat = -3.5

    public func body(content: Content) -> some View {
        let palette = AppTheme.palette(for: visualTheme)
        if palette.isArchive {
            content.overlay {
                Canvas { context, size in
                    let rect = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
                    let len = min(7.0, min(rect.width, rect.height) / 3.0)
                    guard len > 0 else { return }

                    var path = Path()
                    // 左上
                    path.move(to: CGPoint(x: rect.minX + len, y: rect.minY))
                    path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
                    path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + len))
                    // 右上
                    path.move(to: CGPoint(x: rect.maxX - len, y: rect.minY))
                    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + len))
                    // 左下
                    path.move(to: CGPoint(x: rect.minX + len, y: rect.maxY))
                    path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                    path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - len))
                    // 右下
                    path.move(to: CGPoint(x: rect.maxX - len, y: rect.maxY))
                    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - len))

                    context.stroke(path, with: .color(palette.ink.opacity(0.45)), lineWidth: 0.75)
                }
                .allowsHitTesting(false)
            }
        } else {
            content
        }
    }
}

/// 统一卡片容器修饰符（复刻 ContentPanel：纸墨模式下 4.5pt 微圆角 + 0.7pt 发丝细线 + 零投影；原生模式下圆角投影）
public struct ThemeCardPanelModifier: ViewModifier {
    @Environment(\.appVisualTheme) private var visualTheme
    @Environment(\.colorScheme) private var colorScheme
    public var defaultCornerRadius: CGFloat

    public init(defaultCornerRadius: CGFloat = 12) {
        self.defaultCornerRadius = defaultCornerRadius
    }

    public func body(content: Content) -> some View {
        let palette = AppTheme.palette(for: visualTheme)
        let radius = palette.resolvedPanelRadius(defaultRadius: defaultCornerRadius)

        if palette.isArchive {
            content
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(palette.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 0.75)
                )
        } else {
            content
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(palette.surface)
                        .shadow(
                            color: colorScheme == .dark
                                ? Color.black.opacity(0.35)
                                : Color.black.opacity(0.045),
                            radius: colorScheme == .dark ? 3 : 5,
                            x: 0,
                            y: colorScheme == .dark ? 1.5 : 2
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(
                            colorScheme == .dark
                                ? Color.white.opacity(0.08)
                                : Color.black.opacity(0.05),
                            lineWidth: 0.8
                        )
                )
        }
    }
}

/// 搜索输入栏容器修饰符（纸墨模式下采用暖白表面 + 0.7pt 细框 + 4.5pt 圆角；原生模式保持胶囊灰底）
public struct ThemeSearchBarModifier: ViewModifier {
    @Environment(\.appVisualTheme) private var visualTheme

    public init() {}

    public func body(content: Content) -> some View {
        let palette = AppTheme.palette(for: visualTheme)
        if palette.isArchive {
            content
                .background(
                    RoundedRectangle(cornerRadius: palette.searchRadius, style: .continuous)
                        .fill(palette.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: palette.searchRadius, style: .continuous)
                        .strokeBorder(palette.hairline, lineWidth: 0.75)
                )
        } else {
            content
                .background(
                    palette.surfaceSubtle,
                    in: RoundedRectangle(cornerRadius: palette.searchRadius, style: .continuous)
                )
        }
    }
}

/// 筛选胶囊/标签框修饰符（纸墨模式下为克制 4pt 方标 + 细描边；原生模式下保持圆润胶囊）
public struct ThemeChipBackgroundModifier: ViewModifier {
    @Environment(\.appVisualTheme) private var visualTheme
    public let isSelected: Bool
    public var subtleSelection: Bool = false

    public func body(content: Content) -> some View {
        let palette = AppTheme.palette(for: visualTheme)
        if palette.isArchive {
            let fill: Color = isSelected
                ? (subtleSelection ? palette.accentSoft : palette.accent)
                : palette.surface
            let border: Color = isSelected
                ? (subtleSelection ? palette.ink.opacity(0.38) : palette.accent)
                : palette.hairline
            content
                .background(
                    RoundedRectangle(cornerRadius: palette.chipRadius, style: .continuous)
                        .fill(fill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: palette.chipRadius, style: .continuous)
                        .strokeBorder(border, lineWidth: 0.7)
                )
        } else {
            let fill: Color = isSelected
                ? (subtleSelection ? palette.accent.opacity(0.18) : palette.accent)
                : (subtleSelection ? palette.surfaceTertiary : palette.surfaceSubtle)
            content
                .background(fill, in: Capsule())
        }
    }
}

/// 顶栏圆形功能按钮容器修饰符：展开静止态贴合纸墨微线风格，滚入内容/吸顶态在 iOS 26 上转为纯正原生液态玻璃，旧系统保持 Wenku8 glassTint 降级
public struct HeaderFloatingCircleModifier: ViewModifier {
    @Environment(\.appVisualTheme) private var visualTheme
    @ObservedObject private var glassAppearance = AppGlassAppearance.shared
    @Environment(\.colorScheme) private var colorScheme
    public let size: CGFloat
    public let isFloating: Bool
    public let useAccentSoftWhenIdle: Bool

    public func body(content: Content) -> some View {
        let palette = AppTheme.palette(for: visualTheme)

        if isFloating && AppDesignStyle.usesLiquidGlass {
            content
                .frame(width: size, height: size)
                .liquidGlassCircle(interactive: true)
                .contentShape(Circle())
                .animation(.easeInOut(duration: 0.20), value: isFloating)
        } else {
            let isDark = (colorScheme == .dark)
            let opacity = min(max(glassAppearance.glassOpacity, 0.0), 1.0)

            let fillColor: Color = {
                if isFloating {
                    return AppTheme.glassTintColor(for: colorScheme, opacity: opacity).opacity(opacity)
                }
                if palette.isArchive {
                    return palette.surface
                }
                return useAccentSoftWhenIdle ? palette.accentSoft : palette.surfaceSubtle
            }()

            let borderColor: Color = {
                if isFloating {
                    let borderScale = max(0.25, opacity)
                    return isDark
                        ? Color.white.opacity(0.14 * borderScale)
                        : Color.black.opacity(0.06 * borderScale)
                }
                return palette.isArchive ? palette.hairline : Color.clear
            }()

            let shadowScale = max(0.15, opacity)

            content
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(fillColor)
                        .shadow(
                            color: isFloating
                                ? Color.black.opacity((isDark ? 0.34 : 0.11) * shadowScale)
                                : .clear,
                            radius: isFloating ? 8 : 0,
                            x: 0,
                            y: isFloating ? 2 : 0
                        )
                )
                .overlay(
                    Circle()
                        .strokeBorder(borderColor, lineWidth: isFloating ? 0.5 : 0.7)
                )
                .contentShape(Circle())
                .animation(.easeInOut(duration: 0.20), value: isFloating)
        }
    }
}

/// 顶栏胶囊功能按钮容器修饰符：展开静止态贴合纸墨/原生风格，滚入内容/吸顶态在 iOS 26 上转为纯正原生液态玻璃，旧系统保持 Wenku8 glassTint 降级
public struct HeaderFloatingCapsuleModifier: ViewModifier {
    @Environment(\.appVisualTheme) private var visualTheme
    @ObservedObject private var glassAppearance = AppGlassAppearance.shared
    @Environment(\.colorScheme) private var colorScheme
    public let height: CGFloat
    public let isFloating: Bool

    public func body(content: Content) -> some View {
        let palette = AppTheme.palette(for: visualTheme)

        if isFloating && AppDesignStyle.usesLiquidGlass {
            content
                .frame(height: height)
                .liquidGlassCapsule(interactive: true)
                .contentShape(Capsule())
                .animation(.easeInOut(duration: 0.20), value: isFloating)
        } else {
            let isDark = (colorScheme == .dark)
            let opacity = min(max(glassAppearance.glassOpacity, 0.0), 1.0)

            let fillColor: Color = {
                if isFloating {
                    return AppTheme.glassTintColor(for: colorScheme, opacity: opacity).opacity(opacity)
                }
                return palette.isArchive ? palette.surface : palette.surfaceSubtle
            }()

            let borderColor: Color = {
                if isFloating {
                    let borderScale = max(0.25, opacity)
                    return isDark
                        ? Color.white.opacity(0.14 * borderScale)
                        : Color.black.opacity(0.06 * borderScale)
                }
                return palette.isArchive ? palette.hairline : Color.clear
            }()

            let shadowScale = max(0.15, opacity)

            if palette.isArchive && !isFloating {
                content
                    .frame(height: height)
                    .background(
                        RoundedRectangle(cornerRadius: palette.chipRadius, style: .continuous)
                            .fill(fillColor)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: palette.chipRadius, style: .continuous)
                            .strokeBorder(borderColor, lineWidth: 0.7)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: palette.chipRadius, style: .continuous))
                    .animation(.easeInOut(duration: 0.20), value: isFloating)
            } else {
                content
                    .frame(height: height)
                    .background(
                        Capsule()
                            .fill(fillColor)
                            .shadow(
                                color: isFloating
                                    ? Color.black.opacity((isDark ? 0.34 : 0.11) * shadowScale)
                                    : .clear,
                                radius: isFloating ? 8 : 0,
                                x: 0,
                                y: isFloating ? 2 : 0
                            )
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(borderColor, lineWidth: isFloating ? 0.5 : 0.7)
                    )
                    .contentShape(Capsule())
                    .animation(.easeInOut(duration: 0.20), value: isFloating)
            }
        }
    }
}

public extension View {
    func themeCardPanel(defaultCornerRadius: CGFloat = 12) -> some View {
        modifier(ThemeCardPanelModifier(defaultCornerRadius: defaultCornerRadius))
    }

    func themeSearchBarContainer() -> some View {
        modifier(ThemeSearchBarModifier())
    }

    func themeChipBackground(isSelected: Bool, subtleSelection: Bool = false) -> some View {
        modifier(ThemeChipBackgroundModifier(isSelected: isSelected, subtleSelection: subtleSelection))
    }

    func headerFloatingCircleStyle(
        size: CGFloat = 34,
        isFloating: Bool = false,
        useAccentSoftWhenIdle: Bool = false
    ) -> some View {
        modifier(
            HeaderFloatingCircleModifier(
                size: size,
                isFloating: isFloating,
                useAccentSoftWhenIdle: useAccentSoftWhenIdle
            )
        )
    }

    func headerFloatingCapsuleStyle(
        height: CGFloat = 34,
        isFloating: Bool = false
    ) -> some View {
        modifier(HeaderFloatingCapsuleModifier(height: height, isFloating: isFloating))
    }

    func archiveRegistrationCorners(inset: CGFloat = -3.5) -> some View {
        modifier(ArchiveRegistrationCorners(inset: inset))
    }

    @ViewBuilder
    func themeListRowSurface(_ theme: AppVisualTheme) -> some View {
        if theme.isArchive {
            self.listRowBackground(AppTheme.palette(for: theme).surface)
        } else {
            self
        }
    }
}
