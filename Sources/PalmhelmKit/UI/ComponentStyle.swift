#if canImport(SwiftUI)
import SwiftUI

/// 纸感的按钮样式。两端只在各自的样式定义里按 `tokens.components == nil` 选择沿用旧写法或使用本样式；
/// 其他家族不要使用它（`components` 为 nil 时用默认度量画，只为调用方不必分支，不是给其他家族的入口）。
public struct PalmhelmPaperButtonStyle: ButtonStyle {
    public enum Role: Sendable { case primary, secondary }

    public let role: Role
    public let tokens: PalmhelmThemeTokens

    public init(role: Role, tokens: PalmhelmThemeTokens) {
        self.role = role
        self.tokens = tokens
    }

    public func makeBody(configuration: Configuration) -> some View {
        PaperButtonFace(configuration: configuration, role: role, tokens: tokens)
    }
}

/// 读取环境（禁用、对比度、减少动态效果）必须在视图里进行，所以按钮外观放在这个小视图中。
private struct PaperButtonFace: View {
    let configuration: ButtonStyleConfiguration
    let role: PalmhelmPaperButtonStyle.Role
    let tokens: PalmhelmThemeTokens

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlSize) private var controlSize

    var body: some View {
        // 内边距随 controlSize 变化；字体不在 Kit 里设，由调用方决定（Mac 的主按钮按 controlSize 设字号）。
        let compact = controlSize == .small || controlSize == .mini
        let m = tokens.components ?? .standard
        let shape = RoundedRectangle(cornerRadius: m.controlRadius, style: .continuous)
        let fill = role == .primary ? tokens.color(\.accent) : tokens.color(\.card)
        let text: AnyShapeStyle = role == .primary ? AnyShapeStyle(tokens.color(\.onAccent)) : tokens.primaryText
        let stroke = contrast == .increased ? m.borderWidthIncreased : m.borderWidth
        let pressed = configuration.isPressed

        // 落影是面层背后同样大小的一块，只向下错开 shadowOffset。按下时整体（面层与落影）下移同样距离，
        // 落影恰好落在面层下方被盖住，等于“按下去”。落影不参与布局，底部 padding 预留它的空间。
        configuration.label
            .foregroundStyle(text)
            .padding(.horizontal, compact ? 10 : 14)
            .padding(.vertical, compact ? 3 : 8)
            #if os(iOS)
            .frame(minHeight: 44)
            .contentShape(shape)
            #endif
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(tokens.frame, lineWidth: stroke))
            .background(shape.fill(tokens.frame).offset(y: pressed ? 0 : m.shadowOffset))
            .offset(y: pressed ? m.shadowOffset : 0)
            .padding(.bottom, m.shadowOffset)
            .opacity(isEnabled ? 1 : 0.4)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: pressed)
    }
}

public extension View {
    /// 纸感卡片：卡片底色、frame 描边与连续圆角。不加内边距，内边距由两端的卡片样式决定。
    func palmhelmPaperCard(tokens: PalmhelmThemeTokens) -> some View {
        modifier(PaperCardModifier(tokens: tokens))
    }
}

/// 纸感状态徽章：字色与底色取语义色板（tone 为 nil 时是离线或中性）。只给带 components 的家族（纸感）用，与 palmhelmPaperCard 的约定相同。
public extension View {
    func palmhelmStatusBadge(_ tone: PalmhelmSemanticColor?, tokens: PalmhelmThemeTokens) -> some View {
        modifier(StatusBadgeModifier(tone: tone, tokens: tokens))
    }
}

private struct StatusBadgeModifier: ViewModifier {
    let tone: PalmhelmSemanticColor?
    let tokens: PalmhelmThemeTokens
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let m = tokens.components ?? .standard
        let shape = RoundedRectangle(cornerRadius: m.badgeRadius, style: .continuous)
        let stroke = contrast == .increased ? m.borderWidthIncreased : m.borderWidth
        let (text, fill, edge) = Self.colors(tone, tokens)
        content
            .font(.caption.weight(.semibold))
            .foregroundStyle(text)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(shape.fill(fill))
            .overlay(shape.strokeBorder(edge, lineWidth: stroke))
    }

    /// 字色、底色、描边：tone 为 nil（离线或中性）时用次要字、card2 底与 frame 描边。
    private static func colors(_ tone: PalmhelmSemanticColor?, _ tokens: PalmhelmThemeTokens) -> (AnyShapeStyle, Color, Color) {
        guard let tone else { return (tokens.secondaryText, tokens.color(\.card2), tokens.frame) }
        return (AnyShapeStyle(tokens.statusText(tone)), tokens.statusBackground(tone), tokens.statusText(tone))
    }
}

private struct PaperCardModifier: ViewModifier {
    let tokens: PalmhelmThemeTokens
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let m = tokens.components ?? .standard
        let shape = RoundedRectangle(cornerRadius: m.cardRadius, style: .continuous)
        // 描边规则与按钮一致：对比度设置为增强时加粗，保证边界可见。
        let stroke = contrast == .increased ? m.borderWidthIncreased : m.borderWidth
        content
            .background(shape.fill(tokens.color(\.card)))
            .overlay(shape.strokeBorder(tokens.frame, lineWidth: stroke))
    }
}
#endif
