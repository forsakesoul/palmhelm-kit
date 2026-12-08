import Foundation

// #253 K1：审批、提问作答、计划打回、交回终端四种提交的「送达待确认」状态机（纯值类型，不做 I/O，两端共用）。
// 四种提交都是 POST /v1/approvals/{id}，幂等键相同（审批 id + CAS），所以断线后用 GET detail 的 status 与 decidedBy 就能判定“本机生效 / 别处处理”。
// 不变量：客户端不自动重发（retry 只由用户点击触发）；送达待确认期间保留用户的选择；结果以 Bridge 为准；只放内存（理由和作答文本是私有内容，不落盘不写日志）。

public enum SubmissionKind: Sendable, Equatable { case approval, answer, revise, release }

/// 用户的选择。理由与作答只存内存，用于只读展示和重试时重投同一个选择。
public enum SubmissionChoice: Sendable, Equatable {
    case allowOnce
    case deny(reason: String?)
    case answer([QuestionAnswer])
    case revise(reason: String?)
    case release

    public var kind: SubmissionKind {
        switch self {
        case .allowOnce, .deny: .approval
        case .answer: .answer
        case .revise: .revise
        case .release: .release
        }
    }

    /// 本次提交成功后 Bridge 里的终态（计划的 deny 也走 revise 路径，成功终态同为 denied）。
    var successStatus: ApprovalStatus {
        switch self {
        case .allowOnce, .answer: .allowed
        case .deny, .revise: .denied
        case .release: .withdrawn
        }
    }

    /// 现有按钮文字，用于「已保留你的选择「…」」。
    public var label: String {
        switch self {
        case .allowOnce: KitL10n.string("允许一次")
        case .deny: KitL10n.string("拒绝")
        case .answer: KitL10n.string("提交答案")
        case .revise: KitL10n.string("打回计划")
        case .release: KitL10n.string("交回终端")
        }
    }
}

/// deviceId 就是 `me`：由会话层从当前连接所用令牌的前缀取（`<deviceId>.<secret>`），Kit 不自己猜；scope 隔开不同 Bridge / 账号。
public struct SubmissionKey: Hashable, Sendable {
    public var scope: String, deviceId: String, approvalId: String
    public init(scope: String, deviceId: String, approvalId: String) { self.scope = scope; self.deviceId = deviceId; self.approvalId = approvalId }
}

public enum SubmissionOutcome: Sendable, Equatable {
    /// 本机生效。`response` 只有 200 路径才有（原因投影、hint）；核对路径为 nil。
    case mine(status: ApprovalStatus, response: DecisionResponse?)
    case elsewhere
    case withdrawnByAgent
    case expired
    case unverifiable
    /// 设备失效或 Bridge 拒收：不给重试，展示期过后由用户在待处理卡上重新决定。
    case refused(SubmissionRefusal)
}

public enum SubmissionRefusal: Sendable, Equatable {
    /// POST（首次或重投）401，或 detail 的 401/403，或会话层 authLost：这台设备的令牌已不被接受，等多久都核对不了。会话层随后交给现有撤销流程，Kit 只给结论。
    case auth
    /// 409 之后核对仍是 pending：Bridge 没接受这次提交（设备或 scope 失效），重试只会反复 409，所以不给重试。
    case conflict
}

public enum SubmissionPhase: Sendable, Equatable {
    case submitting
    /// 请求可能已被 Bridge 处理，但应答没回来：等重连后核对。
    case unconfirmed
    case reconciling
    case settled(SubmissionOutcome)
    /// 核对确认目标端没收到：由用户点击重试。
    case retryable
}

public struct SubmissionRecord: Sendable, Equatable {
    public let key: SubmissionKey
    public let choice: SubmissionChoice
    /// 提交那一刻的卡片快照，held 期间继续用它画卡。
    public let view: ApprovalView
    public fileprivate(set) var phase: SubmissionPhase
    fileprivate var origin: ReconcileOrigin = .connectivity
    fileprivate var settledAt: Date?

    public var isSettled: Bool { if case .settled = phase { return true }; return false }
}

fileprivate enum ReconcileOrigin: Sendable, Equatable {
    /// 409 触发：pending 说明被拒收。
    case conflict
    /// 重连后核对：pending 说明没送达，转 retryable。
    case connectivity
    /// 用户点重试前的核对：pending 且未到期才重投。
    case retry
}

public enum SubmitResult: Sendable, Equatable { case started, busy }

/// 核对后会话层要做的事。
public enum ReconcileAction: Sendable, Equatable { case none, resubmit(SubmissionChoice) }

public struct ApprovalSubmissions: Sendable, Equatable {
    public private(set) var records: [SubmissionKey: SubmissionRecord] = [:]
    /// 刚 settled 的结果展示多久后移除（与现有 note 的 10 秒一致）。
    public static let settledDisplay: TimeInterval = 10

    public init() {}

    public func record(_ key: SubmissionKey) -> SubmissionRecord? { records[key] }

    /// 单飞：同一键已有未结记录（含 retryable，它要用户点击处理）时返回 busy，会话层不发请求。
    /// 已 settled 的记录允许同一 id 再次提交（不会发生在同一 Bridge 的同一 id 上，但不该被陈旧记录挡住）。
    public mutating func submit(_ key: SubmissionKey, choice: SubmissionChoice, view: ApprovalView) -> SubmitResult {
        if let r = records[key], !r.isSettled { return .busy }
        records[key] = SubmissionRecord(key: key, choice: choice, view: view, phase: .submitting)
        return .started
    }

    // MARK: 请求结果（事件只在合法阶段生效，重复或乱序事件是空操作）

    /// 200。
    public mutating func ok(_ key: SubmissionKey, _ response: DecisionResponse, now: Date = Date()) {
        guard let r = records[key], r.phase == .submitting || r.phase == .unconfirmed else { return }
        settle(key, .mine(status: ApprovalStatus(rawValue: response.status) ?? r.choice.successStatus, response: response), now)
    }

    /// 400 / 404 / 本地拦截，以及 POST 的 403（read_only）：确定性失败，Bridge 零写入，删除记录，回到现有失败文案与草稿保留逻辑。
    public mutating func definitive(_ key: SubmissionKey) {
        guard records[key]?.phase == .submitting else { return }
        records[key] = nil
    }

    /// 409：Kit 不解析正文，立即核对一次 detail。
    public mutating func conflict(_ key: SubmissionKey) {
        guard records[key]?.phase == .submitting else { return }
        records[key]?.phase = .reconciling
        records[key]?.origin = .conflict
    }

    /// 超时、断线、5xx、解码失败、连接代次变化。
    public mutating func transport(_ key: SubmissionKey) {
        guard records[key]?.phase == .submitting else { return }
        records[key]?.phase = .unconfirmed
    }

    /// 连接代次结束：该 scope 下所有在途提交记为 transport。
    public mutating func abandonInFlight(scope: String) {
        for k in records.keys where k.scope == scope { transport(k) }
    }

    // MARK: 核对

    /// 重连后需要核对的记录（unconfirmed）；会话层逐条调 detail，调用前先 `beginReconcile`。
    public func unconfirmed(scope: String) -> [SubmissionKey] {
        records.values.filter { $0.key.scope == scope && $0.phase == .unconfirmed }.map(\.key).sorted { $0.approvalId < $1.approvalId }
    }

    /// 已转 retryable 的记录：会话层拉到 state 后，挑出“已不在 pending 列表里”的逐条核对，别处已处理或已过期时自动结算，不让“可重试”一直挂着。
    public func retryable(scope: String) -> [SubmissionKey] {
        records.values.filter { $0.key.scope == scope && $0.phase == .retryable }.map(\.key).sorted { $0.approvalId < $1.approvalId }
    }

    /// unconfirmed 或 retryable 进入核对；仍是 pending 时回到 retryable，不重投（重投只由 `retry` 触发）。
    @discardableResult
    public mutating func beginReconcile(_ key: SubmissionKey) -> Bool {
        guard let p = records[key]?.phase, p == .unconfirmed || p == .retryable else { return false }
        records[key]?.phase = .reconciling
        records[key]?.origin = .connectivity
        return true
    }

    /// 用户点重试：只在 unconfirmed / retryable 时允许，先核对，核对仍为 pending 且未到期才重投同一个选择。
    @discardableResult
    public mutating func retry(_ key: SubmissionKey) -> Bool {
        guard let p = records[key]?.phase, p == .unconfirmed || p == .retryable else { return false }
        records[key]?.phase = .reconciling
        records[key]?.origin = .retry
        return true
    }

    /// detail 成功。`now` 用于“到点即过期”（effective 规则：pending 且 now ≥ expiresT 当作 expired，不依赖清扫）。
    @discardableResult
    public mutating func reconciled(_ key: SubmissionKey, view: ApprovalView, now: Date = Date()) -> ReconcileAction {
        guard let r = records[key], r.phase == .reconciling else { return .none }
        let status = ApprovalStatus(rawValue: view.status)
        let expired = status == .expired || (status == .pending && now.timeIntervalSince1970 * 1000 >= Double(view.expiresT))
        if status == .pending && !expired {
            switch r.origin {
            case .conflict: settle(key, .refused(.conflict), now) // 设备或 scope 失效，重试只会反复 409
            case .connectivity: records[key]?.phase = .retryable // 目标端没收到
            case .retry: records[key]?.phase = .submitting; return .resubmit(r.choice)
            }
            return .none
        }
        if expired { settle(key, .expired, now) }
        else if let status, status == r.choice.successStatus, view.decidedBy == key.deviceId { settle(key, .mine(status: status, response: nil), now) }
        // 钩子侧撤回不写 decided_by，本机交回终端会写：withdrawn 要看 decidedBy。
        else if status == .withdrawn, (view.decidedBy ?? "").isEmpty { settle(key, .withdrawnByAgent, now) }
        else { settle(key, .elsewhere, now) }
        return .none
    }

    /// detail 传输失败：等下次重连再核对。
    public mutating func reconcileFailed(_ key: SubmissionKey) {
        guard records[key]?.phase == .reconciling else { return }
        records[key]?.phase = .unconfirmed
    }

    /// detail 404：终态 7 天后清理，无法核对。
    public mutating func notFound(_ key: SubmissionKey, now: Date = Date()) {
        guard records[key]?.phase == .reconciling else { return }
        settle(key, .unverifiable, now)
    }

    /// POST（首次或重投）401，或 detail 的 401/403。
    public mutating func unauthorized(_ key: SubmissionKey, now: Date = Date()) {
        guard let p = records[key]?.phase, p == .reconciling || p == .submitting else { return }
        settle(key, .refused(.auth), now)
    }

    /// 设备失效：scope 下所有未结记录一律拒收；已 settled 的和其他 scope 不动，之后迟到的事件被阶段守卫挡掉。
    public mutating func authLost(scope: String, now: Date = Date()) {
        for (k, r) in records where k.scope == scope && !r.isSettled { settle(k, .refused(.auth), now) }
    }

    // MARK: 投影

    /// 要在卡片列表和请求详情页显示的记录：所有未 settled 的，以及刚 settled 仍在展示期内的。
    /// 同一 id 同时在 held 和 Bridge 的 pending 里时，调用方只显示 held 那张；held 不并入 pendingApprovals（计数、手表、门禁口径不变）。
    public func held(scope: String, now: Date = Date()) -> [SubmissionRecord] {
        records.values.filter { $0.key.scope == scope && Self.isHeld($0, now) }.sorted { $0.key.approvalId < $1.key.approvalId }
    }
    public func isHeld(_ key: SubmissionKey, now: Date = Date()) -> Bool { records[key].map { Self.isHeld($0, now) } ?? false }

    /// 该 id 在 scope 下是否有未结记录（busy 判断：刘海等入口按钮禁用、手表返回 .unknown）。
    public func hasOpenRecord(scope: String, approvalId: String) -> Bool {
        records.values.contains { $0.key.scope == scope && $0.key.approvalId == approvalId && !$0.isSettled }
    }

    /// 移除展示期已过的 settled 记录。
    public mutating func prune(now: Date = Date()) {
        records = records.filter { Self.isHeld($0.value, now) || !$0.value.isSettled }
    }

    /// scope 消失（忘记配对、移除账号）时清掉它的全部记录；代次变化与 stopStream 不清。
    public mutating func remove(scope: String) { records = records.filter { $0.key.scope != scope } }

    private static func isHeld(_ r: SubmissionRecord, _ now: Date) -> Bool {
        guard r.isSettled else { return true }
        return r.settledAt.map { now.timeIntervalSince($0) < settledDisplay } ?? false
    }

    private mutating func settle(_ key: SubmissionKey, _ outcome: SubmissionOutcome, _ now: Date) {
        records[key]?.phase = .settled(outcome)
        records[key]?.settledAt = now
    }
}

// MARK: 文案

public enum SubmissionTone: Sendable, Equatable {
    /// 提交中、核对中。
    case secondary
    /// 送达待确认。
    case warn
    /// 失败可重试、设备失效、被拒收。
    case bad
    /// 卡外说明：本机生效。
    case note
    /// 卡外说明：别处处理、过期、撤回、无法核对。
    case noteWarn
}

public struct SubmissionDisplay: Sendable, Equatable {
    public var text: String
    public var tone: SubmissionTone
    /// 卡片按钮全部禁用，理由和作答输入保持只读（界面内容与已发出的内容一致）。
    public var buttonsDisabled: Bool
    /// 显示「重试」按钮：只有送达待确认与失败可重试；被拒收、设备失效没有重试。
    public var canRetry: Bool
}

public extension SubmissionRecord {
    var display: SubmissionDisplay {
        switch phase {
        case .submitting:
            return SubmissionDisplay(text: KitL10n.string("提交中…"), tone: .secondary, buttonsDisabled: true, canRetry: false)
        case .unconfirmed:
            return SubmissionDisplay(text: KitL10n.format("送达待确认 · 已保留你的选择「%@」，重连后自动核对，不会自动重发", choice.label), tone: .warn, buttonsDisabled: true, canRetry: true)
        case .reconciling:
            return SubmissionDisplay(text: KitL10n.string("正在核对结果…"), tone: .secondary, buttonsDisabled: true, canRetry: false)
        case .retryable:
            return SubmissionDisplay(text: KitL10n.string("没有送达 · 你的选择已保留，点「重试」再提交"), tone: .bad, buttonsDisabled: true, canRetry: true)
        case .settled(let outcome):
            let (text, tone) = Self.settledText(outcome, choice)
            return SubmissionDisplay(text: text, tone: tone, buttonsDisabled: true, canRetry: false)
        }
    }

    private static func settledText(_ outcome: SubmissionOutcome, _ choice: SubmissionChoice) -> (String, SubmissionTone) {
        switch outcome {
        case .refused(.auth): return (KitL10n.string("这台设备已被撤销或需要重新配对，无法确认这次提交"), .bad)
        case .refused(.conflict): return (KitL10n.string("Bridge 没有接受这次提交，可能是这台设备的权限刚变化；请刷新后再处理"), .bad)
        case .mine(_, let response):
            // 核对路径拿不到原因投影（detail 不返回原因正文），所以不说“原文已提交”，只说“核对确认”。
            let confirmed = response == nil
            switch choice {
            case .allowOnce: return (KitL10n.string("已允许一次"), .note)
            case .deny: return (KitL10n.string(confirmed ? "已拒绝（重连后核对确认）" : "已拒绝"), .note)
            case .answer: return (KitL10n.string("答案已提交（由钩子转达给 agent）"), .note)
            case .revise: return (KitL10n.string(confirmed ? "已打回（重连后核对确认）" : "已打回"), .note)
            case .release: return (KitL10n.string("已交回终端"), .note)
            }
        case .elsewhere: return (KitL10n.string("这一条已在别处处理"), .noteWarn)
        case .expired: return (KitL10n.string("已过期，没有提交"), .noteWarn)
        case .withdrawnByAgent: return (KitL10n.string("agent 已撤回这一条"), .noteWarn)
        case .unverifiable: return (KitL10n.string("结果无法核对（记录已清理），请到终端确认"), .noteWarn)
        }
    }
}
