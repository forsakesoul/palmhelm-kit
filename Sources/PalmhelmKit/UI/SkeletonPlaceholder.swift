#if canImport(SwiftUI)
import SwiftUI

// 列表骨架 = 真实行视图 + 占位数据 + redacted：尺寸与真实行同源，任何字号下天然一致（#202）。
// Kit 只提供流光（与 SkeletonBlock 共用 ShimmerGate：减弱动态 / 非前台 / 超过 10 秒即停）与“铺满视口后裁剪”的容器。

private struct SkeletonPlaceholderModifier: ViewModifier {
    let label: String
    @State private var phase: CGFloat = -0.6
    @State private var running = false

    func body(content: Content) -> some View {
        content
            .redacted(reason: .placeholder)
            .overlay {
                // 流光只落在占位灰块上：用同一份 redacted 内容做 mask。
                if running {
                    LinearGradient(colors: [.clear, Color.primary.opacity(0.07), .clear],
                                   startPoint: UnitPoint(x: phase - 0.3, y: 0.5), endPoint: UnitPoint(x: phase + 0.3, y: 0.5))
                        .mask { content.redacted(reason: .placeholder) }
                }
            }
            .shimmerGate($running)
            .onAppear { run(running) }
            .onChange(of: running) { _, r in run(r) }
            .allowsHitTesting(false)                      // 骨架不可点
            .accessibilityElement(children: .ignore)      // 读屏只读 label，不读占位数据
            .accessibilityLabel(label)
    }

    private func run(_ on: Bool) {
        var t = Transaction(animation: nil); t.disablesAnimations = true
        withTransaction(t) { phase = -0.6 }
        guard on else { return }
        withAnimation(PalmhelmMotion.shimmer) { phase = 1.6 } // motion-ok: shimmerGate：非前台 / 减弱动态 / 10 秒后停止
    }
}

public extension View {
    /// 把真实行（带占位数据）变成骨架：redacted 灰块 + 一道流光；不可点，读屏读 `label`（缺省「正在加载」）。
    func skeletonPlaceholder(label: String? = nil) -> some View {
        modifier(SkeletonPlaceholderModifier(label: label ?? KitL10n.string("正在加载")))
    }
}

/// 按行重复铺满提议高度后裁剪：行视图由调用方给（传入行序号，便于占位数据略有变化）。
/// `maxRows` 是退化尺寸的安全上限（需覆盖最大视口 / 最小行高），不是露空的理由。
public struct SkeletonRowsFill<Row: View>: View {
    private let maxRows: Int
    private let label: String?
    private let row: (Int) -> Row

    public init(maxRows: Int = 24, label: String? = nil, @ViewBuilder row: @escaping (Int) -> Row) {
        self.maxRows = max(1, maxRows); self.label = label; self.row = row
    }

    public var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<maxRows, id: \.self) { row($0) }
        }
        .fixedSize(horizontal: false, vertical: true)               // 行按自己的高度排，不被压缩进视口
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()                                                   // 超出视口的行裁掉
        .skeletonPlaceholder(label: label)
    }
}
#endif
