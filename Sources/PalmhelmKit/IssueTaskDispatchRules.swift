import Foundation

// 派发流程中跨端共用的纯规则（Mac 与 iPhone 共用）。签名与语义随 Mac M1–M3 迁入，不改变行为。

/// 目标对账决策（M2 §2.2）：只依据当前候选快照与用户已选项，不把新版本悄悄填回草稿。
public enum IssueTaskTargetReconcile: Equatable, Sendable {
    /// 所选目标仍可用且版本未变：保留选择。
    case keep
    /// 所选目标缺失或不可用：清空选择，回到目标选择。
    case unavailable
    /// 同一目标但版本已变：清版本并要求用户重新确认。
    case versionChanged
    /// 仅有线程锁定且尚未选择：该目标仍可用，可直接进入确认。
    case autoLock(destinationVersion: String)
    /// 既无选择也无可用锁定。
    case none

    /// autoLockUsed：锁定只自动进入一次（M4）；之后锁定只作为提示，需要用户点选或改选。
    public static func decide(selectedId: String?, selectedVersion: String?, lockedId: String?, snapshot: IssueTaskOptions,
                              autoLockUsed: Bool = false) -> IssueTaskTargetReconcile {
        if let id = selectedId {
            guard let t = snapshot.targets.first(where: { $0.targetId == id }), t.usable, let v = t.destinationVersion else { return .unavailable }
            return v == selectedVersion ? .keep : .versionChanged
        }
        if !autoLockUsed, let lock = lockedId, let t = snapshot.targets.first(where: { $0.targetId == lock }), t.usable, let v = t.destinationVersion {
            return .autoLock(destinationVersion: v)
        }
        return .none
    }

    /// 锁定目标在当前快照中不存在或不可用：界面给出「原会话已不可用」提示。
    public static func lockIsUnavailable(lockedId: String?, snapshot: IssueTaskOptions) -> Bool {
        guard let lock = lockedId else { return false }
        return snapshot.targets.first(where: { $0.targetId == lock })?.usable != true
    }
}

/// 精确回跳的匹配（M2 §5）：只认同一 eventKey 的唯一可见条目；0 条或多条都不定位。
public enum IssueTaskRevealRules {
    public static func matchingItemId(_ items: [TranscriptItem], eventKey: String) -> String? {
        let hits = items.filter { $0.receipt?.eventKey == eventKey }
        return hits.count == 1 ? hits[0].id : nil
    }
}

/// 候选查询的纯规则（N1、N2）。
public enum IssueTaskCandidateRule {
    /// 候选作废后是否应立即重查：只在 GitHub 来源已确认、已进入目标步骤、且仍能查看时。
    public static func shouldQuery(isGitHub: Bool, sourceId: String?, pastSourceStep: Bool, canControl: Bool) -> Bool {
        isGitHub && sourceId != nil && pastSourceStep && canControl
    }

    /// 来源仍被允许：只看 sources 清单，不把 gh 暂态（github.available == false）当作撤源（N2）。
    public static func sourceStillAllowed(_ source: String, optionsSources: [String], queriedSources: [String]) -> Bool {
        optionsSources.contains(source) && queriedSources.contains(source)
    }
}

/// 来源广播与 Options 应用的纯规则（M1–M3 §2）。
public enum IssueTaskSourceRevisionRule {
    /// 已安装的 Options 是否对应当前来源广播代次：不对应则 GitHub 草稿、预览与候选都不可用。
    static func optionsCurrent(applied: Int?, current: Int) -> Bool { applied == current }

    /// 读取期间广播代次变化：读取结果不能代表最新来源，需要再读一次最新代次。
    static func shouldReread(startRevision: Int, currentRevision: Int) -> Bool { startRevision != currentRevision }

    /// 已选来源是否仍是同一代：行缺失、代次缺失或代次变化都视为失效；同 ID 不等于同一代。
    /// requireGeneration：广播推进或显式重检时为真，缺代次即不可证明同一代；普通刷新只在行消失或两边代次不等时才视为变化（P2）。
    public static func selectedSourceStillSame(sourceId: String, previous: IssueTaskSource?, fresh: [IssueTaskSource],
                                               requireGeneration: Bool = true) -> Bool {
        guard let now = fresh.first(where: { $0.sourceId == sourceId }), let previous else { return false }
        if requireGeneration {
            guard let before = previous.generation else { return false }
            return before == now.generation
        }
        if let before = previous.generation, let after = now.generation { return before == after }
        return true
    }
}

/// 允许读取后重开原 Issue 的消费条件（M1–M3 §3）：连接、用户导航、当前输入与来源代次都必须仍与确认时一致；任一变化都不劫持导航。
public enum IssueTaskReopenRule {
    public static func shouldReopen(intentEpoch: Int, currentEpoch: Int,
                                    intentNavigation: Int, currentNavigation: Int,
                                    parsed: IssueTaskLocator?, intentRepo: String, intentNumber: Int,
                                    sourceOptionsCurrent: Bool, applied: Int?, intentRevision: Int) -> Bool {
        guard intentEpoch == currentEpoch, intentNavigation == currentNavigation,
              parsed == .link(repo: intentRepo, number: intentNumber),
              sourceOptionsCurrent, let applied, applied >= intentRevision else { return false }
        return true
    }
}

/// 定向 Options 的 gh 暂态（M1–M3 §6）：基础与定向都报 gh 可用，且所选来源在两边都仍允许，才可做 GitHub 预览与确认。
/// 定向报不可用只挡住预览与确认，不撤销来源或目标（它不是撤源）。
enum IssueTaskTargetedGitHubRule {
    static func ready(baseAvailable: Bool, baseSources: [String], targetedAvailable: Bool?, targetedSources: [String], sourceId: String) -> Bool {
        guard baseAvailable, targetedAvailable == true else { return false }
        return baseSources.contains(sourceId) && targetedSources.contains(sourceId)
    }
}

/// 迟到的焦点请求只在仍处于请求时的阶段与连接、且页面存活时移动焦点（§5）；候选迟到或阶段已变都不抢焦点。
public enum IssueTaskStageFocusRule {
    public static func shouldMove<Stage: Equatable>(requested: Stage, current: Stage, requestedEpoch: Int, currentEpoch: Int, alive: Bool) -> Bool {
        alive && requested == current && requestedEpoch == currentEpoch
    }
}
