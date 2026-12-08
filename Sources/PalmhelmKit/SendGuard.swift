import Foundation

/// 发送前确认（#225）：所有发送入口共用这一处判断，两端不各写一份。
public enum SendGuard {
    /// 目标空闲且仍有后台命令时需要先确认；工作中、状态未知、没有该字段（未知或没有）都不拦。
    public static func needsBackgroundConfirm(_ t: TargetSummary?) -> Bool {
        guard let t else { return false }
        return ThreadIdentity.idleLike(t) && ThreadIdentity.backgroundRunning(t)
    }

    public static var backgroundConfirmTitle: String { KitL10n.string("后台命令还在运行") }
    public static var backgroundConfirmMessage: String { KitL10n.string("这个会话空闲，但仍有后台命令在运行。现在发送的消息可能与它们互相影响。") }
    public static var backgroundConfirmAction: String { KitL10n.string("仍然发送") }
}
