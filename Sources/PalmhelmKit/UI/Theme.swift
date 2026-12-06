import Foundation
#if canImport(SwiftUI)
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
#endif

/// 主题家族（h11 设置里的外观）：清蓝为默认，暖橙、松绿、深海与纸感可选，按设备保存。两端共用。
public enum PalmhelmThemeFamily: String, Sendable, CaseIterable, Codable {
    case clearBlue, warmOrange, qoderGreen, deepSea, paper

    public static let standard: PalmhelmThemeFamily = .clearBlue

    /// 设置页可选的家族。纸感需要两端接入页面底、次要字与组件样式后才开放（#250 / #251），届时加入此列表。
    public static let selectable: [PalmhelmThemeFamily] = [.clearBlue, .warmOrange, .qoderGreen, .deepSea]

    public var label: String {
        switch self {
        case .clearBlue: KitL10n.string("清蓝")
        case .warmOrange: KitL10n.string("暖橙")
        case .qoderGreen: KitL10n.string("松绿")
        case .deepSea: KitL10n.string("深海")
        case .paper: KitL10n.string("纸感")
        }
    }
}

/// 一套主题在某一明暗模式下的 token（0xRRGGBB）。字段名与设计表（reins-ios-ia-theme-usage）的列一致。
public struct PalmhelmThemeSwatch: Sendable, Equatable {
    public let accent: UInt32
    public let accentSoft: UInt32
    public let card: UInt32
    public let card2: UInt32
    public let emphasis: UInt32
    public let onAccent: UInt32

    public init(accent: UInt32, accentSoft: UInt32, card: UInt32, card2: UInt32, emphasis: UInt32, onAccent: UInt32) {
        self.accent = accent; self.accentSoft = accentSoft; self.card = card; self.card2 = card2; self.emphasis = emphasis; self.onAccent = onAccent
    }
}

/// 主题化的系统色（纸感等需要自带页面底与次要字的家族）的一明暗一套。字段与设计稿 spec「两端共用的视觉规则」一致；选中底用 accentSoft。
public struct PalmhelmThemeSurface: Sendable, Equatable {
    public let page: UInt32
    public let ink: UInt32
    public let secondary: UInt32
    public let frame: UInt32
    public let rule: UInt32
    public let okBg: UInt32
    public let okText: UInt32
    public let warnBg: UInt32
    public let warnText: UInt32
    public let badBg: UInt32
    public let badText: UInt32

    public init(page: UInt32, ink: UInt32, secondary: UInt32, frame: UInt32, rule: UInt32,
                okBg: UInt32, okText: UInt32, warnBg: UInt32, warnText: UInt32, badBg: UInt32, badText: UInt32) {
        self.page = page; self.ink = ink; self.secondary = secondary; self.frame = frame; self.rule = rule
        self.okBg = okBg; self.okText = okText; self.warnBg = warnBg; self.warnText = warnText; self.badBg = badBg; self.badText = badText
    }
}

/// 纸感组件的度量，取自设计稿 mockup.html：.panel 圆角 7px、.action 5px，按钮落影 0 2px 0。
public struct PalmhelmComponentMetrics: Sendable, Equatable {
    public let cardRadius: CGFloat
    public let controlRadius: CGFloat
    public let borderWidth: CGFloat
    /// 对比度设置为“增强”时的描边宽度。
    public let borderWidthIncreased: CGFloat
    /// 实色落影的纵向偏移（无模糊）。
    public let shadowOffset: CGFloat

    public static let standard = PalmhelmComponentMetrics(
        cardRadius: 7, controlRadius: 5, borderWidth: 1, borderWidthIncreased: 1.5, shadowOffset: 2)
}

/// 浅 / 深两套主题化系统色；要么整对存在，要么没有（不允许只有一边）。
public struct PalmhelmThemeSurfacePair: Sendable, Equatable {
    public let light: PalmhelmThemeSurface
    public let dark: PalmhelmThemeSurface

    public init(light: PalmhelmThemeSurface, dark: PalmhelmThemeSurface) { self.light = light; self.dark = dark }
}

/// 主题 token：浅 / 深两套。表中指定配对（accent 与 onAccent 等）≥ 4.5:1（Advisor 实算）。
/// 「工作中」的点与文字跟 accent。语义色本身不随家族变（见 PalmhelmSemanticColor）；带 surface 的家族（纸感）
/// 经 statusText / statusBackground 改用自己的状态色对。`surface` 为 nil 时所有入口回退系统色与语义色。
public struct PalmhelmThemeTokens: Sendable, Equatable {
    public let light: PalmhelmThemeSwatch
    public let dark: PalmhelmThemeSwatch
    public let surface: PalmhelmThemeSurfacePair?

    public init(light: PalmhelmThemeSwatch, dark: PalmhelmThemeSwatch, surface: PalmhelmThemeSurfacePair? = nil) {
        self.light = light; self.dark = dark; self.surface = surface
    }

    /// 组件度量（圆角、描边、落影）。只有带 surface 的家族（纸感）返回值；其余家族为 nil，两端沿用现有样式。
    public var components: PalmhelmComponentMetrics? { surface == nil ? nil : .standard }

    public static func tokens(_ family: PalmhelmThemeFamily) -> PalmhelmThemeTokens {
        switch family {
        case .clearBlue:
            PalmhelmThemeTokens(
                light: PalmhelmThemeSwatch(accent: 0x245AC7, accentSoft: 0xE7EEFC, card: 0xFFFFFF, card2: 0xF0F3F9, emphasis: 0x183E83, onAccent: 0xFFFFFF),
                dark: PalmhelmThemeSwatch(accent: 0x8CB4FF, accentSoft: 0x213653, card: 0x191D25, card2: 0x272E3A, emphasis: 0xD0E0FF, onAccent: 0x102445))
        case .warmOrange:
            PalmhelmThemeTokens(
                light: PalmhelmThemeSwatch(accent: 0xB53C1D, accentSoft: 0xFCE9E2, card: 0xFFFFFF, card2: 0xF5F0EC, emphasis: 0x7C2D18, onAccent: 0xFFFFFF),
                dark: PalmhelmThemeSwatch(accent: 0xFF9A78, accentSoft: 0x42271F, card: 0x1B1D21, card2: 0x282B31, emphasis: 0xFFD5C5, onAccent: 0x301208))
        case .qoderGreen:
            PalmhelmThemeTokens(
                light: PalmhelmThemeSwatch(accent: 0x255A41, accentSoft: 0xE3EFDD, card: 0xFFFFFF, card2: 0xF2F4F2, emphasis: 0x1B4330, onAccent: 0xFDFDFD),
                dark: PalmhelmThemeSwatch(accent: 0x8FC07E, accentSoft: 0x22351E, card: 0x181C17, card2: 0x242B22, emphasis: 0xD4EBC9, onAccent: 0x10220E))
        case .deepSea:
            PalmhelmThemeTokens(
                light: PalmhelmThemeSwatch(accent: 0x1A4A5E, accentSoft: 0xE2EDF0, card: 0xFFFFFF, card2: 0xEEF2F3, emphasis: 0x102D3B, onAccent: 0xF7F5EC),
                dark: PalmhelmThemeSwatch(accent: 0x7FC3D6, accentSoft: 0x173440, card: 0x151B1E, card2: 0x212B30, emphasis: 0xCFE9F0, onAccent: 0x0C2631))
        case .paper:
            PalmhelmThemeTokens(
                light: PalmhelmThemeSwatch(accent: 0xA33B1B, accentSoft: 0xFAE9C4, card: 0xFFFDF7, card2: 0xEFEBDF, emphasis: 0x7A2C14, onAccent: 0xFFFDF7),
                dark: PalmhelmThemeSwatch(accent: 0xFFA987, accentSoft: 0x453721, card: 0x2D2B25, card2: 0x343229, emphasis: 0xFFD9C9, onAccent: 0x31170F),
                surface: PalmhelmThemeSurfacePair(
                    light: PalmhelmThemeSurface(page: 0xF7F3E9, ink: 0x24231F, secondary: 0x625E54, frame: 0x3C3931, rule: 0xC8C0AE,
                                                okBg: 0xE4F2E8, okText: 0x255940, warnBg: 0xFAEBC9, warnText: 0x674711, badBg: 0xF8E5E0, badText: 0x8C352A),
                    dark: PalmhelmThemeSurface(page: 0x24231E, ink: 0xF5EFE0, secondary: 0xC1B8A6, frame: 0xA39985, rule: 0x625C4F,
                                               okBg: 0x233B30, okText: 0xA4DBB8, warnBg: 0x443720, warnText: 0xF5CF85, badBg: 0x482D29, badText: 0xFFC1B6)))
        }
    }
}

/// 语义色：成功 / 等你 / 错误。本身不随主题家族变；深色错误文字 #FF7B72、浅色 #C62828（h11 spec「深色」节）。
/// 浅色 ok / warn 作文字，对 #FFFFFF、家族浅色 card2 与 12% 叠白底都 ≥ 4.6:1（#247 余量）；warn 作胶囊底的旧值见 IdentityPalette。
public enum PalmhelmSemanticColor: Sendable, CaseIterable {
    case ok, warn, bad

    public var light: UInt32 {
        switch self { case .ok: 0x1B7931; case .warn: 0x915F19; case .bad: 0xC62828 }
    }
    public var dark: UInt32 {
        switch self { case .ok: 0x3FB950; case .warn: 0xE3B341; case .bad: 0xFF7B72 }
    }
}

#if canImport(SwiftUI)
extension PalmhelmThemeTokens {
    /// 随系统明暗切换的颜色（复用 PalmhelmIdentityPalette.adaptive）。
    public func color(_ key: KeyPath<PalmhelmThemeSwatch, UInt32>) -> Color {
        PalmhelmIdentityPalette.adaptive(light: light[keyPath: key], dark: dark[keyPath: key])
    }

    private func surfaceColor(_ key: KeyPath<PalmhelmThemeSurface, UInt32>, fallback: Color) -> Color {
        guard let p = surface else { return fallback }
        return PalmhelmIdentityPalette.adaptive(light: p.light[keyPath: key], dark: p.dark[keyPath: key])
    }

    /// 页面底：纸感为纸色，其余家族为系统分组底。
    public var pageBackground: Color {
        #if canImport(UIKit)
        surfaceColor(\.page, fallback: Color(uiColor: .systemGroupedBackground))
        #elseif canImport(AppKit)
        surfaceColor(\.page, fallback: Color(nsColor: .windowBackgroundColor))
        #endif
    }

    /// 正文与次要字。回退用层级样式（HierarchicalShapeStyle），不用 Color.primary / Color.secondary：
    /// 那两个是固定色，层级样式才会随父前景与 vibrancy 变化，回退必须保留系统行为。
    public var primaryText: AnyShapeStyle {
        surface == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(surfaceColor(\.ink, fallback: .primary))
    }
    public var secondaryText: AnyShapeStyle {
        surface == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(surfaceColor(\.secondary, fallback: .secondary))
    }

    /// 分隔线（rule）。
    public var separator: Color {
        #if canImport(UIKit)
        surfaceColor(\.rule, fallback: Color(uiColor: .separator))
        #elseif canImport(AppKit)
        surfaceColor(\.rule, fallback: Color(nsColor: .separatorColor))
        #endif
    }

    /// 描边（frame）：纸感为主轮廓，其余家族回退分隔线。
    public var frame: Color { surfaceColor(\.frame, fallback: separator) }

    /// 选中底：accentSoft（纸感的 accentSoft 即选中暖黄 FAE9C4 / 453721）。
    public var selection: Color { color(\.accentSoft) }

    /// 语义色的文字：纸感用主题状态色对，其余家族回退 PalmhelmSemanticColor。
    public func statusText(_ s: PalmhelmSemanticColor) -> Color {
        let key: KeyPath<PalmhelmThemeSurface, UInt32>
        switch s { case .ok: key = \.okText; case .warn: key = \.warnText; case .bad: key = \.badText }
        return surfaceColor(key, fallback: s.color)
    }

    /// 语义色的底（12% 叠白）：纸感用主题状态底，其余家族回退 s.color 的 12% 透明度。
    /// 已知上限：状态底叠在 card2 上时，浅色 ok / warn 的对比度最低约 4.13:1（warn 叠 F5F0EC）。当前两端没有这种用法。
    public func statusBackground(_ s: PalmhelmSemanticColor) -> Color {
        let key: KeyPath<PalmhelmThemeSurface, UInt32>
        switch s { case .ok: key = \.okBg; case .warn: key = \.warnBg; case .bad: key = \.badBg }
        return surfaceColor(key, fallback: s.color.opacity(0.12))
    }
}

extension PalmhelmSemanticColor {
    /// 随系统明暗切换的语义色。
    public var color: Color { PalmhelmIdentityPalette.adaptive(light: light, dark: dark) }
}
#endif
