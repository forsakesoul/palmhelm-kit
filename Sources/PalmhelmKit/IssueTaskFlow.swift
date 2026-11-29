import Foundation

// #21 S2：派发流程的共享规则（两端共用，不各写一套）。网络细节经 IssueTaskTransport 注入，便于用延迟假响应测试。

/// 派发需要的网络操作。BridgeClient 即实现。
public protocol IssueTaskTransport: Sendable {
    func issueTaskOptions() async throws -> IssueTaskOptions
    func issueTaskList(sourceId: String, page: Int) async throws -> IssueTaskListPage
    func issueTaskDetail(sourceId: String, number: Int) async throws -> IssueTaskDetail
    func issueTaskPreview(_ request: IssueTaskRequest) async throws -> IssueTaskPreview
    func issueTaskCreate(_ request: IssueTaskRequest) async throws -> IssueTaskCreated
    /// 以下三个方法为 #160 Kit 第一部分新增；协议扩展给出默认实现，只实现旧 5 个方法的测试替身无需修改。
    func issueTaskOptions(_ query: IssueTaskOptionsQuery) async throws -> IssueTaskOptions
    func issueTaskList(sourceId: String, state: IssueTaskIssueState, page: Int) async throws -> IssueTaskListPage
    func issueTaskComments(sourceId: String, number: Int, cursor: String?) async throws -> IssueTaskCommentPage
    /// K2b：领取写请求与历史读取；旧实现不支持时按 unsupported 处理。
    func issueTaskClaimCheck(claimId: String, generation: String) async throws -> IssueTaskClaimResult
    func issueTaskClaimRelease(claimId: String, generation: String) async throws -> IssueTaskClaimResult
    func issueTaskHistory(_ query: IssueTaskHistoryQuery, cursor: String?) async throws -> IssueTaskHistoryPage
    /// 来源写方法（Kit O1-018）：远程路径经此注入，测试替身可替换；旧实现不支持时按 unsupported 处理。
    func addSource(repo: String) async throws -> IssueTaskSourceResult
    func removeSource(sourceId: String, generation: String) async throws -> IssueTaskSourceResult
}

public extension IssueTaskTransport {
    func issueTaskClaimCheck(claimId: String, generation: String) async throws -> IssueTaskClaimResult {
        throw IssueTaskError.unsupported
    }
    func issueTaskClaimRelease(claimId: String, generation: String) async throws -> IssueTaskClaimResult {
        throw IssueTaskError.unsupported
    }
    func issueTaskHistory(_ query: IssueTaskHistoryQuery, cursor: String?) async throws -> IssueTaskHistoryPage {
        throw IssueTaskError.unsupported
    }
    func addSource(repo: String) async throws -> IssueTaskSourceResult {
        throw IssueTaskError.unsupported
    }
    func removeSource(sourceId: String, generation: String) async throws -> IssueTaskSourceResult {
        throw IssueTaskError.unsupported
    }

    /// 旧实现只支持默认请求：其余一律按旧 Bridge 处理。
    func issueTaskOptions(_ query: IssueTaskOptionsQuery) async throws -> IssueTaskOptions {
        guard query == IssueTaskOptionsQuery() else { throw IssueTaskError.unsupported }
        return try await issueTaskOptions()
    }
    func issueTaskList(sourceId: String, state: IssueTaskIssueState, page: Int) async throws -> IssueTaskListPage {
        guard state == .open else { throw IssueTaskError.unsupported }
        return try await issueTaskList(sourceId: sourceId, page: page)
    }
    func issueTaskComments(sourceId: String, number: Int, cursor: String?) async throws -> IssueTaskCommentPage {
        throw IssueTaskError.unsupported
    }
}

extension BridgeClient: IssueTaskTransport {
    public func addSource(repo: String) async throws -> IssueTaskSourceResult {
        try await issueTaskAddSource(repo: repo)
    }
    public func removeSource(sourceId: String, generation: String) async throws -> IssueTaskSourceResult {
        try await issueTaskRemoveSource(sourceId: sourceId, generation: generation)
    }
}

/// 失败后的恢复动作：作废预览、重新读取来源或选项，由用户显式重新预览或重选（不悄悄续用旧身份）。
public enum IssueTaskRecovery: Codable, Equatable, Sendable {
    case none
    case repreview
    case refreshDetail
    case refreshOptions
}

/// 失败的分类：服务端固定拒绝、结果未知（请求可能已到达）、旧 Bridge。
public enum IssueTaskFailure: Equatable, Sendable {
    case refused(code: String?, recovery: IssueTaskRecovery)
    case unknown
    case legacyBridge
    /// 本机门禁拦下（勿扰、暂停、断线、只读等）：没有发出请求，文案即门禁原因。
    case blocked(String)
}

/// 本机门禁的拒绝：会话层在发出请求之前抛出，保证被拦下时零请求。
public struct IssueTaskBlocked: Error, Equatable, Sendable {
    public let reason: String
    public init(reason: String) { self.reason = reason }
}

/// 一次异步操作在连接代次核对之后的结论。`discarded` 表示发起后连接已变化，结果不得落到新连接上。
public enum IssueTaskResolution<Value: Sendable>: Sendable {
    case value(Value)
    case failed(IssueTaskFailure)
    case discarded
}

public enum IssueTaskFlow {
    public static func classify(_ error: Error) -> IssueTaskFailure {
        if let b = error as? IssueTaskBlocked { return .blocked(b.reason) }
        guard let e = error as? IssueTaskError else { return .unknown }
        switch e {
        case .unsupported: return .legacyBridge
        case let .http(_, code, _, _): return .refused(code: code, recovery: recovery(for: code))
        }
    }

    public static func recovery(for code: String?) -> IssueTaskRecovery {
        switch code {
        case "source_changed": return .refreshDetail
        case "destination_changed", "target_unavailable": return .refreshOptions
        case "preview_changed", "stale_request": return .repreview
        case "issue_claimed", "claim_changed": return .refreshDetail
        default: return .none
        }
    }

    /// 结果只在发起时的范围内有效：连接代次与草稿版本都必须一致（A1-190 F1）。任一变化即丢弃，不回显、不导航、不写入草稿。
    public static func resolve<Value: Sendable>(_ result: Result<Value, Error>, started: IssueTaskScope, current: IssueTaskScope) -> IssueTaskResolution<Value> {
        guard started == current else { return .discarded }
        switch result {
        case let .success(value): return .value(value)
        case let .failure(error): return .failed(classify(error))
        }
    }
}

/// 异步操作的作用域：发起时的连接代次与草稿版本。
public struct IssueTaskScope: Equatable, Sendable {
    public let epoch: Int
    public let draft: Int
    public init(epoch: Int, draft: Int) { self.epoch = epoch; self.draft = draft }
}

/// 结果未知的提交：只保存在当前 sheet 内，保存完整、不可变的请求（含 UUID 与 textDigest）。只能原样重投核对（A1-192 R2）。
public struct IssueTaskPendingSubmission: Equatable, Sendable {
    public let request: IssueTaskRequest
    public let summary: String
    public let targetId: String
    public init(request: IssueTaskRequest, summary: String, targetId: String) {
        self.request = request; self.summary = summary; self.targetId = targetId
    }
}

/// 最新选择序号：每次点选递增；返回的读取只采纳最新的一次（A1-192 R1）。
public struct IssueTaskSelectionGate: Sendable {
    private var latest = 0
    public init() {}
    /// 发起一次选择，返回它的序号。
    public mutating func next() -> Int {
        latest += 1
        return latest
    }
    /// 只有最新选择的结果才采纳；更早发起的结果一律丢弃。
    public func isLatest(_ sequence: Int) -> Bool { sequence == latest }
}

/// 领取写请求（check / release）的结论（A2-plan2b §2.3）。
public enum IssueTaskClaimOutcome: Equatable, Sendable {
    case released(cancelled: Int, mayStillRun: Bool)
    /// 核对后仍持有；缺 status 时按 unknown 处理。
    case stillHeld(state: IssueTaskClaimState, lastCheckedAt: Int64?)
    case refused(code: String?)
    /// 网络失败或结果不明：不自动重试，刷新详情后由用户决定。
    case unknown
}

extension IssueTaskFlow {
    public static func claimOutcome(_ result: Result<IssueTaskClaimResult, Error>) -> IssueTaskClaimOutcome {
        switch result {
        case let .success(r) where r.released:
            return .released(cancelled: r.cancelledCount, mayStillRun: r.mayStillRun)
        case let .success(r):
            let state = r.status.map { IssueTaskClaimState(rawValue: $0) ?? .unknown } ?? .unknown
            return .stillHeld(state: state, lastCheckedAt: r.lastCheckedAt)
        case let .failure(error):
            // 旧 Bridge 没有领取路由：给出升级提示，而不是「结果不明」。
            if let e = error as? IssueTaskError, e.isUnsupportedBridge { return .refused(code: "bridge_unsupported") }
            guard let e = error as? IssueTaskError, case let .http(_, code, _, _) = e else { return .unknown }
            return .refused(code: code)
        }
    }

    /// 除停机与 busy 外，领取写请求的任何结果都刷新详情：卡片以服务端为准，不在本机推演。
    public static func claimRefreshesDetail(_ outcome: IssueTaskClaimOutcome) -> Bool {
        if case let .refused(code) = outcome { return code != "shutting_down" && code != "busy" }
        return true
    }
}

extension IssueTaskFlow {
    /// 确认只发出一次：原请求原样交给传输层（不重建 UUID 或正文）。
    public static func createOnce(_ transport: IssueTaskTransport, _ request: IssueTaskRequest) async -> Result<IssueTaskCreated, Error> {
        do { return .success(try await transport.issueTaskCreate(request)) } catch { return .failure(error) }
    }
}

/// 一次 Create 的结果分类（A2-plan2 §2.3，delta §2.2 的终态表）。只有 accepted、acceptedReceiptExpired、staleRejected 是终态。
public enum IssueTaskSubmitOutcome: Codable, Equatable, Sendable {
    case accepted(eventKey: String)
    /// 410 receipt_expired：已受理（v2 与旧格式都是），按已受理处理，同时清草稿。
    case acceptedReceiptExpired
    /// 409 stale_request：只有 v2 会出现，已确定陈旧；回到草稿重新预览，之后用新键。
    case staleRejected
    /// 非终态：Bridge 给出了确定的拒绝，这次没有入队；待核对提交保留。
    case refused(code: String?, recovery: IssueTaskRecovery, holderLabel: String?)
    /// 网络失败、超时、解码失败：没有确定答复，待核对提交保留，且不能放弃。
    case unknown
    /// options 404（旧 Bridge 已不支持），原请求无法收束。
    case legacyBridge
    /// 本机门禁在发出请求之前拦下（勿扰、暂停、断线、只读等）：零请求、非终态、不能据此放弃。
    case blocked(reason: String)

    public var isTerminal: Bool {
        switch self {
        case .accepted, .acceptedReceiptExpired, .staleRejected: return true
        case .refused, .unknown, .legacyBridge, .blocked: return false
        }
    }

    public var clearsDraft: Bool {
        switch self {
        case .accepted, .acceptedReceiptExpired: return true
        case .staleRejected, .refused, .unknown, .legacyBridge, .blocked: return false
        }
    }
}

extension IssueTaskFlow {
    /// 把 Create 的结果映射为 outcome。202 按已受理；410 receipt_expired 按已受理；409 stale_request 为终态陈旧；
    /// 其它 HTTP 错误是 Bridge 的确定答复（refused）；网络等没有答复的情况是 unknown。
    public static func submitOutcome(_ result: Result<IssueTaskCreated, Error>) -> IssueTaskSubmitOutcome {
        switch result {
        case let .success(created):
            // 异常 202（accepted 为假或 eventKey 为空）不当作受理。
            guard created.accepted, !created.eventKey.isEmpty else { return .unknown }
            return .accepted(eventKey: created.eventKey)
        case let .failure(error):
            if let b = error as? IssueTaskBlocked { return .blocked(reason: b.reason) }
            guard let e = error as? IssueTaskError else { return .unknown }
            switch e {
            case .unsupported:
                return .legacyBridge
            case let .http(status, code, _, holderLabel):
                if status == 410, code == "receipt_expired" { return .acceptedReceiptExpired }
                if status == 409, code == "stale_request" { return .staleRejected }
                return .refused(code: code, recovery: recovery(for: code), holderLabel: holderLabel)
            }
        }
    }
}

/// 本机受保护存储里的「待核对提交」（A2-plan2 §2.3）：完整、不可变的原 Create 请求加绑定信息，以及最近一次确定答复。
/// 存储与文件保护在两端实现；这里只定义内容、编码与恢复判定。正文不在其中，只有原请求（手工来源的标题与说明除外，它们是用户自己的输入）。
public struct IssueTaskPendingRecord: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1
    public let schemaVersion: Int
    /// 两端提供的稳定 Bridge 标识（不用每次重启都会变的 connectionEpoch）。
    public let bridgeScope: String
    public let deviceId: String
    public let draftId: String?
    public let createdAt: Int64
    public let request: IssueTaskRequest
    /// 最近一次按原请求重投的结果；决定「放弃这条提交」是否可见（delta §2.2）。
    public private(set) var lastOutcome: IssueTaskSubmitOutcome?

    /// 只有 clientMsgId 与 textDigest 都存在的确认请求才能形成记录；否则返回 nil。
    public static func make(bridgeScope: String, deviceId: String, draftId: String?, createdAt: Int64, request: IssueTaskRequest) -> IssueTaskPendingRecord? {
        guard request.clientMsgId != nil, request.textDigest != nil else { return nil }
        return IssueTaskPendingRecord(schemaVersion: currentSchemaVersion, bridgeScope: bridgeScope, deviceId: deviceId,
                                      draftId: draftId, createdAt: createdAt, request: request, lastOutcome: nil)
    }

    private init(schemaVersion: Int, bridgeScope: String, deviceId: String, draftId: String?, createdAt: Int64,
                 request: IssueTaskRequest, lastOutcome: IssueTaskSubmitOutcome?) {
        self.schemaVersion = schemaVersion; self.bridgeScope = bridgeScope; self.deviceId = deviceId
        self.draftId = draftId; self.createdAt = createdAt; self.request = request; self.lastOutcome = lastOutcome
    }

    /// 记录一次重投的结果（只保留最近一次）。`.blocked` 是确定的零发送，不属于「最近一次重投的答复」，调用方不得记录它。
    public mutating func record(_ outcome: IssueTaskSubmitOutcome) { lastOutcome = outcome }

    /// 「放弃这条提交」可见：最近一次拿到了 Bridge 的确定答复（refused 或 legacyBridge）。`.unknown` 或从未重投时不可见。
    public var canDiscard: Bool {
        switch lastOutcome {
        case .refused, .legacyBridge: return true
        case .accepted, .acceptedReceiptExpired, .staleRejected, .unknown, .blocked, .none: return false
        }
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }

    /// 恢复：nil 为没有记录；schemaVersion 不认识、解码失败、或绑定不符时为 lost（只提示，不重投）。
    /// 调用方必须按 (bridgeScope, deviceId) 分槽存储：否则连到另一个 Bridge 时会误报 lost，用户确认后原记录即丢失。
    public static func restore(_ data: Data?, bridgeScope: String, deviceId: String) -> IssueTaskPendingRestore {
        guard let data else { return .none }
        guard let record = try? JSONDecoder().decode(IssueTaskPendingRecord.self, from: data),
              record.schemaVersion == currentSchemaVersion,
              record.bridgeScope == bridgeScope, record.deviceId == deviceId else { return .lost }
        return .pending(record)
    }
}

/// 恢复结果：没有记录、有可重投的记录、或记录已失效。
public enum IssueTaskPendingRestore: Equatable, Sendable {
    case none
    case pending(IssueTaskPendingRecord)
    case lost
}
