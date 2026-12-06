import Foundation
import Testing
@testable import PalmhelmKit

// h10a K3：主题 token 与语义色的精确值（来源：reins-ios-ia-theme-usage/spec.md 表；错误色来自 h11 spec「深色」节）。
@Suite struct ThemeTokensTests {
    @Test func clearBlueIsDefaultAndExact() {
        #expect(PalmhelmThemeFamily.standard == .clearBlue)
        let t = PalmhelmThemeTokens.tokens(.clearBlue)
        #expect(t.light == PalmhelmThemeSwatch(accent: 0x245AC7, accentSoft: 0xE7EEFC, card: 0xFFFFFF, card2: 0xF0F3F9, emphasis: 0x183E83, onAccent: 0xFFFFFF))
        #expect(t.dark == PalmhelmThemeSwatch(accent: 0x8CB4FF, accentSoft: 0x213653, card: 0x191D25, card2: 0x272E3A, emphasis: 0xD0E0FF, onAccent: 0x102445))
    }

    @Test func warmOrangeExact() {
        let t = PalmhelmThemeTokens.tokens(.warmOrange)
        #expect(t.light == PalmhelmThemeSwatch(accent: 0xB53C1D, accentSoft: 0xFCE9E2, card: 0xFFFFFF, card2: 0xF5F0EC, emphasis: 0x7C2D18, onAccent: 0xFFFFFF))
        #expect(t.dark == PalmhelmThemeSwatch(accent: 0xFF9A78, accentSoft: 0x42271F, card: 0x1B1D21, card2: 0x282B31, emphasis: 0xFFD5C5, onAccent: 0x301208))
    }

    @Test func qoderGreenExact() {
        let t = PalmhelmThemeTokens.tokens(.qoderGreen)
        #expect(t.light == PalmhelmThemeSwatch(accent: 0x255A41, accentSoft: 0xE3EFDD, card: 0xFFFFFF, card2: 0xF2F4F2, emphasis: 0x1B4330, onAccent: 0xFDFDFD))
        #expect(t.dark == PalmhelmThemeSwatch(accent: 0x8FC07E, accentSoft: 0x22351E, card: 0x181C17, card2: 0x242B22, emphasis: 0xD4EBC9, onAccent: 0x10220E))
    }

    @Test func deepSeaExact() {
        let t = PalmhelmThemeTokens.tokens(.deepSea)
        #expect(t.light == PalmhelmThemeSwatch(accent: 0x1A4A5E, accentSoft: 0xE2EDF0, card: 0xFFFFFF, card2: 0xEEF2F3, emphasis: 0x102D3B, onAccent: 0xF7F5EC))
        #expect(t.dark == PalmhelmThemeSwatch(accent: 0x7FC3D6, accentSoft: 0x173440, card: 0x151B1E, card2: 0x212B30, emphasis: 0xCFE9F0, onAccent: 0x0C2631))
    }

    @Test func deepSeaRawValueRoundTripsAndUnknownIsNil() {
        #expect(PalmhelmThemeFamily(rawValue: "deepSea") == .deepSea)
        #expect(PalmhelmThemeFamily(rawValue: "missingFamily") == nil)
        #expect(PalmhelmThemeFamily.standard == .clearBlue)
    }

    @Test func familyLabelsAreChinese() {
        #expect(PalmhelmThemeFamily.allCases.map(\.label) == ["清蓝", "暖橙", "松绿", "深海", "纸感"])
    }

    // 设置页可选家族不含纸感（纸感待两端接入后再开放）；列表是 allCases 的子集。
    @Test func selectableExcludesPaperUntilSurfacesAreWired() {
        #expect(!PalmhelmThemeFamily.selectable.contains(.paper))
        #expect(Set(PalmhelmThemeFamily.selectable).isSubset(of: Set(PalmhelmThemeFamily.allCases)))
        #expect(PalmhelmThemeFamily.selectable == [.clearBlue, .warmOrange, .qoderGreen, .deepSea])
    }

    // 语义色不随家族变；错误色深浅分别为 #FF7B72 / #C62828。
    @Test func semanticColorsExact() {
        #expect(PalmhelmSemanticColor.bad.light == 0xC62828 && PalmhelmSemanticColor.bad.dark == 0xFF7B72)
        #expect(PalmhelmSemanticColor.ok.light == 0x1B7931 && PalmhelmSemanticColor.ok.dark == 0x3FB950)
        #expect(PalmhelmSemanticColor.warn.light == 0x915F19 && PalmhelmSemanticColor.warn.dark == 0xE3B341)
    }

    // #247：浅色 ok / warn 作文字，对 #FFFFFF、四个家族浅色 card2、以及 12% 叠白的状态底都 ≥ 4.6:1（余量防换算误差）。
    @Test func lightSemanticTextMeetsContrastOnEverySurface() {
        let cards: [UInt32] = [0xFFFFFF, 0xF0F3F9, 0xF5F0EC, 0xF2F4F2, 0xEEF2F3]
        for c in [PalmhelmSemanticColor.ok, .warn] {
            let text = c.light
            let statusBg = blend(text, over: 0xFFFFFF, alpha: 0.12)
            for bg in cards + [statusBg] {
                #expect(contrast(text, bg) >= 4.6, "\(c) 浅色文字 \(String(text, radix: 16)) 对 \(String(bg, radix: 16))")
            }
        }
    }

    // #247 陷阱：等你胶囊的深字压在胶囊底（旧 warn 值）上，两套明暗都须 ≥ 4.5:1。
    @Test func urgencyPillDarkTextMeetsContrast() {
        #expect(contrast(PalmhelmIdentityPalette.pillWarnText, PalmhelmIdentityPalette.pillWarnFillLight) >= 4.5)
        #expect(contrast(PalmhelmIdentityPalette.pillWarnText, PalmhelmIdentityPalette.pillWarnFillDark) >= 4.5)
    }

    // 纸感：精确值（设计稿 spec「两端共用的视觉规则」表与 #248 任务单）。
    @Test func paperExact() {
        let t = PalmhelmThemeTokens.tokens(.paper)
        #expect(t.light == PalmhelmThemeSwatch(accent: 0xA33B1B, accentSoft: 0xFAE9C4, card: 0xFFFDF7, card2: 0xEFEBDF, emphasis: 0x7A2C14, onAccent: 0xFFFDF7))
        #expect(t.dark == PalmhelmThemeSwatch(accent: 0xFFA987, accentSoft: 0x453721, card: 0x2D2B25, card2: 0x343229, emphasis: 0xFFD9C9, onAccent: 0x31170F))
    }

    // 纸感的主题化系统色：浅 / 深的配对全部 ≥ 4.5（frame / page ≥ 3.0）。
    @Test func paperSurfacePairsMeetContrast() throws {
        let t = PalmhelmThemeTokens.tokens(.paper)
        let pair = try #require(t.surface)
        for (s, sw) in [(pair.light, t.light), (pair.dark, t.dark)] {
            #expect(contrast(s.ink, s.page) >= 4.5, "ink/page")
            #expect(contrast(s.ink, sw.card) >= 4.5, "ink/card")
            #expect(contrast(s.secondary, s.page) >= 4.5, "secondary/page")
            #expect(contrast(s.secondary, sw.card) >= 4.5, "secondary/card")
            #expect(contrast(s.secondary, sw.card2) >= 4.5, "secondary/card2")
            #expect(contrast(s.okText, s.okBg) >= 4.5, "okText/okBg")
            #expect(contrast(s.warnText, s.warnBg) >= 4.5, "warnText/warnBg")
            #expect(contrast(s.badText, s.badBg) >= 4.5, "badText/badBg")
            #expect(contrast(s.ink, sw.accentSoft) >= 4.5, "ink/accentSoft（选中底）")
            #expect(contrast(s.frame, s.page) >= 3.0, "frame/page")
        }
    }

    // 其余四套家族不带主题化系统色：沿用系统色与语义色，外观不变。
    @Test func classicFamiliesHaveNoSurface() {
        for f in [PalmhelmThemeFamily.clearBlue, .warmOrange, .qoderGreen, .deepSea] {
            let t = PalmhelmThemeTokens.tokens(f)
            #expect(t.surface == nil, "\(f) 不应有主题化系统色")
        }
    }

    // 指定配对 ≥ 4.5:1（按 WCAG 相对亮度实算）：onAccent 在 accent 上、emphasis 在 accentSoft 上。
    @Test func specifiedPairsMeetContrast() {
        for f in PalmhelmThemeFamily.allCases {
            let t = PalmhelmThemeTokens.tokens(f)
            for s in [t.light, t.dark] {
                #expect(contrast(s.onAccent, s.accent) >= 4.5, "\(f) onAccent/accent")
                #expect(contrast(s.emphasis, s.accentSoft) >= 4.5, "\(f) emphasis/accentSoft")
            }
        }
    }

    private func luminance(_ v: UInt32) -> Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let r = lin(Double((v >> 16) & 0xFF) / 255), g = lin(Double((v >> 8) & 0xFF) / 255), b = lin(Double(v & 0xFF) / 255)
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }
    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (hi, lo) = (max(luminance(a), luminance(b)), min(luminance(a), luminance(b)))
        return (hi + 0.05) / (lo + 0.05)
    }
    /// 前景按 alpha 叠在底色上的实色（sRGB，逐通道线性混合）。
    private func blend(_ fg: UInt32, over bg: UInt32, alpha: Double) -> UInt32 {
        func mix(_ shift: UInt32) -> UInt32 {
            let f = Double((fg >> shift) & 0xFF), b = Double((bg >> shift) & 0xFF)
            return UInt32((f * alpha + b * (1 - alpha)).rounded())
        }
        return (mix(16) << 16) | (mix(8) << 8) | mix(0)
    }
}
