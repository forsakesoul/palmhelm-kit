import Foundation

/// 发送前确认（#225）：所有发送入口共用这一处判断，两端不各写一份。
public enum SendGuard {
    /// 目标空闲且仍有后台命令时需要先确认；工作中、状态未知、没有该字段（未知或没有）都不拦。
    public static func needsBackgroundConfirm(_ t: TargetSummary?) -> Bool {
        guard let t else { return false }
        return ThreadIdentity.idleLike(t) && ThreadIdentity.backgroundRunning(t)
    }

    /// 目标明确声明不能发送（capabilities.send == false，运行在普通终端的会话）。只看 capabilities，不按 runtime 推断；
    /// 没有 capabilities（旧 Bridge）或没有 send（Herdr、palmhelm run）都不拦。
    public static func targetReadOnly(_ t: TargetSummary?) -> Bool { t?.capabilities?.send == false }

    /// 只读目标的固定说明（与「设备只读」无关，不要混用）。
    public static var plainTargetNote: String { KitL10n.string("这个会话在普通终端里运行，只能查看和审批。用 palmhelm run 启动的会话可以从这里发送。") }

    public static var backgroundConfirmTitle: String { KitL10n.string("后台命令还在运行") }
    public static var backgroundConfirmMessage: String { KitL10n.string("这个会话空闲，但仍有后台命令在运行。现在发送的消息可能与它们互相影响。") }
    public static var backgroundConfirmAction: String { KitL10n.string("仍然发送") }
}
