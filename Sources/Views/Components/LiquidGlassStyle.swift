import Foundation
import SwiftUI

// MARK: - 跨版本导航与兼容组件（iOS 15 ~ iOS 26 统一单分支构建）

/// 判断当前运行环境是否启用了 iOS 26 原生 Liquid Glass 视觉体系
/// - Xcode 16 / iOS 15 兼容包（含 UIDesignRequiresCompatibility = true）返回 false，保持经典 iOS 15~18 样式
/// - Xcode 26 构建且运行于 iOS 26+（未开启兼容模式）返回 true，启用新版 Liquid Glass 样式
public enum AppDesignStyle {
    public static var usesLiquidGlass: Bool {
        if Bundle.main.object(forInfoDictionaryKey: "UIDesignRequiresCompatibility") as? Bool == true {
            return false
        }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return true
        }
        #endif
        return false
    }
}

/// 跨版本导航栈容器：iOS 16+ / iOS 26 使用原生 NavigationStack，iOS 15 自动降级为 NavigationView(.stack)
public struct CompatNavigationContainer<Content: View>: View {
    private let content: () -> Content

    public init(@ViewBuilder content: @escaping () -> Content) {
        self.content = content
    }

    public var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack {
                content()
            }
        } else {
            NavigationView {
                content()
            }
            .navigationViewStyle(.stack)
        }
    }
}

/// 跨版本 Liquid Glass 分组容器：Xcode 26 + iOS 26 使用原生 GlassEffectContainer，旧系统直接透传
public struct CompatGlassEffectContainer<Content: View>: View {
    private let spacing: CGFloat?
    private let content: () -> Content

    public init(spacing: CGFloat? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

/// 替代 iOS 16+ 的 LabeledContent，在 iOS 15+ 统一呈现标准左标签右内容布局
public struct CompatLabeledContent<Content: View>: View {
    private let title: String
    private let content: () -> Content

    public init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    public init(_ title: String, value: String) where Content == Text {
        self.title = title
        self.content = {
            Text(value)
                .foregroundColor(.secondary)
        }
    }

    public var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .foregroundColor(.primary)
            Spacer(minLength: 8)
            content()
        }
    }
}

// MARK: - iOS 26 原生液态玻璃 (Liquid Glass) + iOS 15~18 毛玻璃优雅降级

public extension View {
    /// 胶囊形原生液态玻璃背景（iOS 26 原生 Liquid Glass；旧系统降级为 .ultraThinMaterial）
    @ViewBuilder
    func liquidGlassCapsule(
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let base = tint.map { Glass.regular.tint($0) } ?? Glass.regular
            let glass = interactive ? base.interactive() : base
            self.glassEffect(glass, in: Capsule())
        } else {
            self
                .background(
                    Capsule()
                        .fill(tint?.opacity(0.35) ?? Color.clear)
                        .background(.ultraThinMaterial, in: Capsule())
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                )
                .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
        }
        #else
        self
            .background(
                Capsule()
                    .fill(tint?.opacity(0.35) ?? Color.clear)
                    .background(.ultraThinMaterial, in: Capsule())
            )
            .overlay(
                Capsule()
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
        #endif
    }

    /// 圆形原生液态玻璃背景（iOS 26 原生 Liquid Glass；旧系统降级为 .ultraThinMaterial）
    @ViewBuilder
    func liquidGlassCircle(
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let base = tint.map { Glass.regular.tint($0) } ?? Glass.regular
            let glass = interactive ? base.interactive() : base
            self.glassEffect(glass, in: Circle())
        } else {
            self
                .background(
                    Circle()
                        .fill(tint?.opacity(0.35) ?? Color.clear)
                        .background(.ultraThinMaterial, in: Circle())
                )
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                )
                .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
        }
        #else
        self
            .background(
                Circle()
                    .fill(tint?.opacity(0.35) ?? Color.clear)
                    .background(.ultraThinMaterial, in: Circle())
            )
            .overlay(
                Circle()
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
        #endif
    }

    /// 连续圆角矩形原生液态玻璃背景（iOS 26 原生 Liquid Glass；旧系统降级为 .ultraThinMaterial）
    @ViewBuilder
    func liquidGlassRoundedRect(
        cornerRadius: CGFloat = 18,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let base = tint.map { Glass.regular.tint($0) } ?? Glass.regular
            let glass = interactive ? base.interactive() : base
            self.glassEffect(glass, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            self
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(tint?.opacity(0.35) ?? Color.clear)
                        .background(
                            .ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                )
                .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
        }
        #else
        self
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(tint?.opacity(0.35) ?? Color.clear)
                    .background(
                        .ultraThinMaterial,
                        in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
            )
            .shadow(color: Color.black.opacity(0.18), radius: 8, y: 3)
        #endif
    }

    /// 跨版本半屏 Sheet 修饰符：iOS 26 原生 Liquid Glass 弹窗；iOS 16.4+ 带圆角与 detents；iOS 16.0 带 detents；iOS 15 原生全屏弹窗
    @ViewBuilder
    func readerLiquidGlassSheet(
        fractions: [CGFloat]? = nil,
        cornerRadius: CGFloat = 32
    ) -> some View {
        if #available(iOS 16.4, *) {
            if let fractions {
                let detents = Set(fractions.map { PresentationDetent.fraction($0) })
                self
                    .presentationDetents(detents)
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(cornerRadius)
            } else {
                self
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationCornerRadius(cornerRadius)
            }
        } else if #available(iOS 16.0, *) {
            if let fractions {
                let detents = Set(fractions.map { PresentationDetent.fraction($0) })
                self
                    .presentationDetents(detents)
                    .presentationDragIndicator(.visible)
            } else {
                self
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        } else {
            self
        }
    }

    // MARK: - iOS 15 通用兼容修饰符

    /// 兼容 iOS 16+ 的 presentationDetents（固定高度）
    @ViewBuilder
    func compatPresentationDetentsHeight(_ height: CGFloat) -> some View {
        if #available(iOS 16.0, *) {
            self.presentationDetents([.height(height)])
        } else {
            self
        }
    }

    /// 兼容 iOS 16+ 的 presentationDragIndicator(.visible)
    @ViewBuilder
    func compatPresentationDragIndicatorVisible() -> some View {
        if #available(iOS 16.0, *) {
            self.presentationDragIndicator(.visible)
        } else {
            self
        }
    }

    /// 兼容 iOS 16+ 的 scrollDismissesKeyboard(.interactively)
    @ViewBuilder
    func compatScrollDismissesKeyboard() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollDismissesKeyboard(.interactively)
        } else {
            self
        }
    }

    /// 兼容 iOS 16+ 的 scrollIndicators
    @ViewBuilder
    func compatScrollIndicatorsHidden(_ hidden: Bool) -> some View {
        if #available(iOS 16.0, *) {
            self.scrollIndicators(hidden ? .hidden : .automatic)
        } else {
            self
        }
    }

    /// 兼容 iOS 16+ 的 scrollContentBackground(.hidden)
    @ViewBuilder
    func compatScrollContentBackgroundHidden() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(.hidden)
        } else {
            self
        }
    }

    /// iOS 26 原生顶部透明渐隐液态钟罩（Scroll Edge Soft Effect）；iOS 15~18 保持透传由外层雾化衬底兜底
    @ViewBuilder
    func compatTopScrollEdgeSoftEffect() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), AppDesignStyle.usesLiquidGlass {
            self
                .scrollEdgeEffectHidden(false, for: .top)
                .scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// 隐藏 iOS 26 原生底部滚动边缘模糊（改由 Wenku8 同款纯高斯 DockUnderlay 接管）；iOS 15~18 透传
    @ViewBuilder
    func compatBottomScrollEdgeHidden(_ hidden: Bool = true) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), AppDesignStyle.usesLiquidGlass {
            self.scrollEdgeEffectHidden(hidden, for: .bottom)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// 跨版本将右上角两枚按钮拆分为独立玻璃气泡（iOS 26 通过 ToolbarSpacer(.fixed) 物理分隔，iOS 15 零歧义编译）
    @ViewBuilder
    func compatSplitTrailingToolbar<First: View, Second: View>(
        @ViewBuilder first: @escaping () -> First,
        @ViewBuilder second: @escaping () -> Second
    ) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), AppDesignStyle.usesLiquidGlass {
            self.toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    first()
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) {
                    second()
                }
            }
        } else {
            self.toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    first()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    second()
                }
            }
        }
        #else
        self.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                first()
            }
            ToolbarItem(placement: .topBarTrailing) {
                second()
            }
        }
        #endif
    }

    /// 跨版本左侧 1 枚 + 右侧 2 枚独立分隔工具栏（用于沉浸橱窗原生 Liquid Glass 顶栏）
    @ViewBuilder
    func compatSplitLeadingAndTrailingToolbar<Leading: View, First: View, Second: View>(
        enabled: Bool,
        @ViewBuilder leading: @escaping () -> Leading,
        @ViewBuilder trailingFirst: @escaping () -> First,
        @ViewBuilder trailingSecond: @escaping () -> Second
    ) -> some View {
        if enabled {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                self.toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        leading()
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        trailingFirst()
                    }
                    ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    ToolbarItem(placement: .topBarTrailing) {
                        trailingSecond()
                    }
                }
            } else {
                self
            }
            #else
            self
            #endif
        } else {
            self
        }
    }

    /// 兼容 iOS 16+ 的 toolbar(.hidden/.visible, for: .navigationBar)
    @ViewBuilder
    func compatNavigationBarHidden(_ hidden: Bool) -> some View {
        if #available(iOS 16.0, *) {
            self.toolbar(hidden ? .hidden : .visible, for: .navigationBar)
        } else {
            self.navigationBarHidden(hidden)
        }
    }

    /// 兼容 iOS 16+ 的深色导航栏背景
    @ViewBuilder
    func compatToolbarBackgroundDark() -> some View {
        if #available(iOS 16.0, *) {
            self
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarBackground(Color.black.opacity(0.85), for: .navigationBar)
                .toolbarColorScheme(.dark, for: .navigationBar)
        } else {
            self
        }
    }

    /// 兼容 iOS 16+ 的 lineLimit(_:reservesSpace:)
    @ViewBuilder
    func compatLineLimitReservesSpace(_ limit: Int, fallbackHeight: CGFloat) -> some View {
        if #available(iOS 16.0, *) {
            self.lineLimit(limit, reservesSpace: true)
        } else {
            self
                .lineLimit(limit)
                .frame(height: fallbackHeight, alignment: .topLeading)
        }
    }
}

/// 顶部栏通用设置入口按钮（与书架 / 发现 / 足迹顶栏视觉与交互一致）
public struct HeaderSettingsButton: View {
    @Environment(\.appVisualTheme) private var visualTheme
    public var buttonSize: CGFloat
    public var iconSize: CGFloat
    public var isFloating: Bool

    public init(buttonSize: CGFloat = 34, iconSize: CGFloat = 15.5, isFloating: Bool = false) {
        self.buttonSize = buttonSize
        self.iconSize = iconSize
        self.isFloating = isFloating
    }

    public var body: some View {
        let palette = AppTheme.palette(for: visualTheme)
        NavigationLink {
            SettingsView(embeddedInNavigation: true)
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(palette.ink)
                .headerFloatingCircleStyle(size: buttonSize, isFloating: isFloating)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开设置")
    }
}
