import Foundation

// #21 S2：从 Palmhelm 派发 Issue / 需求任务。Kit 只做契约（DTO、请求形状）、固定文案与纯规则；
// 界面（sheet、列表、确认页）在两端。服务端是唯一的正文生成点，客户端不拼模板。

public enum IssueTaskPath {
    public static let options = "/v1/issue-tasks/options"
    public static let githubIssues = "/v1/issue-tasks/github/issues"
    public static let preview = "/v1/issue-tasks/preview"
    public static let create = "/v1/issue-tasks"
    public static let githubSources = "/v1/issue-tasks/github/sources"
    public static func githubIssue(sourceId: String, number: Int) -> String { "\(githubIssues)/\(sourceId)/\(number)" }
    public static func githubComments(sourceId: String, number: Int) -> String { "\(githubIssue(sourceId: sourceId, number: number))/comments" }
    // K2b：领取（B3）与历史（B4）。Mac 本机改走 Hook 前缀，同一 body 与应答。
    public static let history = "/v1/issue-tasks/history"
    public static func claimCheck(_ id: String) -> String { "/v1/issue-tasks/claims/\(id)/check" }
    public static func claimRelease(_ id: String) -> String { "/v1/issue-tasks/claims/\(id)/release" }
    public static func hookClaimCheck(_ id: String) -> String { "/hooks/github/claims/\(id)/check" }
    public static func hookClaimRelease(_ id: String) -> String { "/hooks/github/claims/\(id)/release" }
}

/// `GET /v1/issue-tasks/options`。
public struct IssueTaskOptions: Decodable, Equatable, Sendable {
    /// 派发总开关（Bridge 派发关闭时手工需求也不可用）。
    public let createSupported: Bool
    public let dispatchEnabled: Bool
    public let github: IssueTaskGitHub
    public let sources: [IssueTaskSource]
    public let targets: [IssueTaskTarget]
    public let maxPromptUnits: Int
    /// Bridge 0.3.11 起给出（["zh","en"]）；缺失 = 旧 Bridge，只会生成中文模板。未知成员原样保留、不影响解码。
    public let templateLanguages: [String]?
    /// 会话推荐（#160 Bridge-C）：仅当请求带的 sourceId 与此相同时推荐才有效；缺失或不同即无推荐。
    public var recommendFor: String? = nil
    /// 能力位（A2-plan2 §1）：缺失即旧 Bridge，只发旧格式。K2a 只解码，接线后生效。
    public var issueDispatchV2: IssueTaskDispatchV2? = nil
}

/// options.issueDispatchV2：Bridge 支持的 v2 能力。claims、history 在 K2b 才使用。
public struct IssueTaskDispatchV2: Decodable, Equatable, Sendable {
    public let intents: [String]
    public let templateVersion: Int
    public let claims: Bool
    public let history: Bool
}

/// 任务模板（Bridge 生成的固定外壳）的语言；只影响模板，不翻译 Issue 标题/正文/附言。
public enum IssueTaskTemplateLanguage: String, Codable, Sendable { case zh, en }

public struct IssueTaskGitHub: Decodable, Equatable, Sendable {
    public let available: Bool
    /// 不可用的固定原因（如 `github_unavailable`）；可用时为 nil。
    public let reason: String?
    /// GitHub 来源是否可用（gh 可用且允许列表非空）；与手工需求的 `createSupported` 分开（spec §3）。
    public let createSupported: Bool
    /// 以下字段均可选：旧 Bridge 不给出时为 nil（Bridge-A/C 起给出）。
    public var sourceManagementSupported: Bool? = nil
    public var canManageSources: Bool? = nil
    public var viewerKnown: Bool? = nil
    public var readV2Supported: Bool? = nil
    /// 只有管理方在 `discover=1` 时才会收到。
    public var discoveredRepos: [String]? = nil
    /// 设备视角的 viewer 键（A1 裁决 1）：GitHub 草稿以 Bridge scope + viewerKey 为键；待核对提交只绑定 Bridge scope 与设备，不随账号变化。缺失则 GitHub 草稿门禁关闭。
    public var viewerKey: String? = nil
    public var readV2: Bool { readV2Supported == true }
}

public struct IssueTaskSource: Decodable, Equatable, Hashable, Sendable {
    public let sourceId: String
    public let repo: String
    /// 删除来源所需的代次（十进制字符串）；缺失或非法时远程移除必须禁用（Q7）。
    public var generation: String? = nil
}

public struct IssueTaskTarget: Decodable, Equatable, Hashable, Sendable {
    public let targetId: String
    public let label: String
    /// 可派发时给出目的地版本（不透明）；不可用时为 nil，`reason` 给出固定原因。
    public let destinationVersion: String?
    public let reason: String?
    /// "sensitive"：label 被 Bridge 的敏感规则替换成占位，客户端显示本地化占位（label 不是真名，不可当数据用）。
    public var labelPlaceholder: String? = nil
    /// Bridge-C 起的显示名（agent 与项目同名时只为项目名）；旧 Bridge 为 nil，回落到 label。
    public var displayName: String? = nil
    public var displayNamePlaceholder: String? = nil
    public var engine: String? = nil
    public var pane: String? = nil
    /// 只有 options 带 recommendFor 时才有：目标的仓库与来源一致，或最近派发时刻（UTC 毫秒，无则 nil）。
    public var repoMatch: Bool? = nil
    public var lastDispatchedForRepo: Int64? = nil
    public var usable: Bool { destinationVersion != nil }
    public var displayLabel: String { IssueTaskPlaceholder.text(label, labelPlaceholder) }
    /// 显示名：新 Bridge 用 displayName（含占位），旧 Bridge 回落到 displayLabel。
    public var displayTitle: String { displayName.map { IssueTaskPlaceholder.text($0, displayNamePlaceholder) } ?? displayLabel }
}

/// Bridge 对 Issue 来源字段的敏感占位标记（`<field>Placeholder:"sensitive"`）：只用于显示，被占位的值不可作为可派发正文。
public enum IssueTaskPlaceholder {
    public static func text(_ raw: String, _ marker: String?) -> String { marker == "sensitive" ? KitL10n.string("（已隐藏）") : raw }
}

/// `GET /v1/issue-tasks/github/issues?sourceId&page` 的一页。
public struct IssueTaskListPage: Decodable, Equatable, Sendable {
    public let items: [IssueTaskListItem]
    public let page: Int
    /// Bridge-A 起的增量；旧 Bridge 缺失即 nil（hasMore 为 nil 时由 IssueTaskIssueList 按旧 Bridge 规则推断）。
    public var viewerKnown: Bool? = nil
    public var hasMore: Bool? = nil
    public var nextPage: Int? = nil
}

public struct IssueTaskListItem: Decodable, Equatable, Hashable, Sendable, Identifiable {
    public let number: Int
    public var id: Int { number }
    public let title: String
    public let state: String
    public let updatedAt: String
    public let url: String
    public var titlePlaceholder: String? = nil
    public var labels: [IssueTaskLabel]? = nil
    public var createdByViewer: Bool? = nil
    public var assignedToViewer: Bool? = nil
    public var displayTitle: String { IssueTaskPlaceholder.text(title, titlePlaceholder) }
    public var isClosed: Bool { state == "closed" }
}

/// `GET /v1/issue-tasks/github/issues/{sourceId}/{number}`：白名单字段、正文（已过出站检查）与来源版本。
public struct IssueTaskDetail: Decodable, Equatable, Sendable {
    public let number: Int
    public let title: String
    public let state: String
    public let updatedAt: String
    public let url: String
    public let body: String
    public let sourceVersion: String
    public var titlePlaceholder: String? = nil
    public var bodyPlaceholder: String? = nil
    public var labels: [IssueTaskLabel]? = nil
    public var createdByViewer: Bool? = nil
    public var assignedToViewer: Bool? = nil
    /// K2b：领取历史已知（B3）与当前活跃领取；旧 Bridge 缺字段即 nil，领取卡为 unsupported。
    public var claimHistoryKnown: Bool? = nil
    public var claim: IssueTaskClaim? = nil
    public var displayTitle: String { IssueTaskPlaceholder.text(title, titlePlaceholder) }
    public var displayBody: String { IssueTaskPlaceholder.text(body, bodyPlaceholder) }
    public var isClosed: Bool { state == "closed" }
}

// MARK: K2b 领取（A2-plan2b §2.1，B3 契约）

/// 详情里的活跃领取：claimId 为 32 位小写 hex；generation 为正 Int64 十进制字符串，原样回传，不转数字。
public struct IssueTaskClaim: Codable, Equatable, Sendable {
    public let claimId: String
    public let generation: String
    public let status: String
    public var targetId: String? = nil
    public var holderLabel: String? = nil
    /// UTC 毫秒。
    public var lastCheckedAt: Int64? = nil
    public var state: IssueTaskClaimState { IssueTaskClaimState(rawValue: status) ?? .unknown }
    public var lastChecked: Date? { lastCheckedAt.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
}

public enum IssueTaskClaimState: String, Sendable {
    case holding, needsCheck = "needs_check", targetInvalid = "target_invalid", unknown
}

/// check / release 的 200 应答。已释放时省略 status；仍持有时带与卡片同枚举的 status。
public struct IssueTaskClaimResult: Decodable, Equatable, Sendable {
    public let released: Bool
    public let cancelledCount: Int
    public let mayStillRun: Bool
    public var lastCheckedAt: Int64? = nil
    public var status: String? = nil
}

/// 领取写请求的请求体。BridgeClient 与 Mac 的 HookClient 共用，保证与 Bridge 的严格解析一致（键按字典序）。
public enum IssueTaskClaimBody {
    public static func validClaimId(_ s: String) -> Bool { s.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil }
    public static func validGeneration(_ s: String) -> Bool {
        guard s.range(of: "^[1-9][0-9]{0,18}$", options: .regularExpression) != nil else { return false }
        return Int64(s).map { String($0) == s } ?? false // 19 位的溢出值 Int64 解析失败，拒绝
    }

    private struct Check: Encodable { let generation: String }
    private struct Release: Encodable { let generation: String; let confirmed = true }

    /// `{"generation":"N"}`。调用方须先用 validGeneration 校验。
    public static func check(generation: String) -> Data { encode(Check(generation: generation)) }
    /// `{"confirmed":true,"generation":"N"}`。confirmed 恒为 true，只在用户二次确认后发出。
    public static func release(generation: String) -> Data { encode(Release(generation: generation)) }

    private static func encode<T: Encodable>(_ value: T) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(value)) ?? Data()
    }
}

// MARK: K2b 历史（A2-plan2b H2–H4，B4 契约）

/// `GET /v1/issue-tasks/history` 的一页。`manualOnly` 为真表示本页因无可信账号且未筛选而只含手工记录（B4 Owner 采纳）。
public struct IssueTaskHistoryPage: Decodable, Equatable, Sendable {
    public let items: [IssueTaskHistoryItem]
    /// 末页为 null；非末页为不透明游标。
    public let nextCursor: String?
    public var manualOnly: Bool? = nil
}

public struct IssueTaskHistoryItem: Decodable, Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable { case hidden, manual, github, unknown }
    public struct Source: Decodable, Equatable, Sendable {
        public let kind: String
        public var sourceId: String? = nil
        public var number: Int? = nil
        public var url: String? = nil
    }
    public struct Target: Decodable, Equatable, Sendable {
        public let id: String
        public var label: String? = nil
        public let available: Bool
    }

    /// 只作 UI 行键，不能用于详情或管理操作。
    public let id: String
    /// UTC 毫秒。
    public let acceptedAt: Int64
    public let dispatchState: String
    public let sourceHidden: Bool
    public var source: Source? = nil
    public var target: Target? = nil
    public var intent: String? = nil
    public var eventKey: String? = nil
    public var claim: IssueTaskClaim? = nil
    /// 只在确实归因到这一条时为 true；没有这个字段表示不归因。
    public var claimReleased: Bool? = nil

    public var kind: Kind {
        if sourceHidden { return .hidden }
        switch source?.kind {
        case "manual": return .manual
        case "github": return .github
        default: return .unknown
        }
    }
    public var phase: IssueTaskHistoryPhase { IssueTaskHistoryPhase(dispatchState) }
    public var accepted: Date { Date(timeIntervalSince1970: Double(acceptedAt) / 1000) }
}

public struct IssueTaskHistoryQuery: Equatable, Sendable {
    /// 默认 20；超出 1–50 的值在这里截到区间内，不发非法参数。
    public let limit: Int
    /// 16 位小写 hex；nil 表示不筛选。
    public let sourceId: String?

    public init(limit: Int = 20, sourceId: String? = nil) {
        self.limit = min(50, max(1, limit))
        self.sourceId = sourceId
    }
}

/// 历史的恢复：游标失效（409）从首屏重来；仓库不在允许清单（404）清掉筛选。
public enum IssueTaskHistoryRecovery: Equatable, Sendable { case restartFirstPage, clearSourceFilter, none }

public extension IssueTaskHistoryRecovery {
    static func forError(_ error: Error) -> IssueTaskHistoryRecovery {
        guard case let .http(_, code, _, _)? = error as? IssueTaskError else { return .none }
        switch code {
        case "source_changed": return .restartFirstPage
        case "not_found": return .clearSourceFilter
        default: return .none
        }
    }
}

public extension IssueTaskHistoryQuery {
    /// 分页 key（H4）：换筛选或 limit 即换 key，在途旧页作废。
    var pagerKey: String { "history|\(sourceId ?? "*")|\(limit)" }
}

public extension IssueTaskPager where Item == IssueTaskHistoryItem {
    /// 历史页：游标原样进入下一页；hasMore 由 nextCursor 决定（末页为 null）。
    @discardableResult
    mutating func accept(_ p: IssueTaskHistoryPage, for r: Request) -> Bool {
        accept(p.items, hasMore: p.nextCursor != nil, nextCursor: p.nextCursor, for: r)
    }
}

/// `POST /v1/issue-tasks/preview` 的结果：`text` 是待发的完整正文，确认时只回传 `textDigest`。
public struct IssueTaskPreview: Decodable, Equatable, Sendable {
    public let text: String
    public let textDigest: String
    public let destinationVersion: String
    public let sourceVersion: String?
    /// v2 预览响应（B2）：旧 Bridge 缺失即 nil。previewVersion 是确认时必须回传的 HMAC。
    public var intent: String? = nil
    public var templateVersion: Int? = nil
    public var previewVersion: String? = nil
}

/// `POST /v1/issue-tasks` 的 202：只证明已入队（不是执行结果）。
public struct IssueTaskCreated: Decodable, Equatable, Sendable {
    public let accepted: Bool
    public let eventKey: String
}

/// 请求里的来源。GitHub 只带 sourceId、number、version；手工只带标题、说明与可选参考链接。
public enum IssueTaskSourceInput: Codable, Equatable, Sendable {
    case github(sourceId: String, number: Int, version: String)
    case manual(title: String, description: String, referenceUrl: String?)

    enum Keys: String, CodingKey { case kind, sourceId, number, version, title, description, referenceUrl }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        switch self {
        case let .github(sourceId, number, version):
            try c.encode("github", forKey: .kind)
            try c.encode(sourceId, forKey: .sourceId)
            try c.encode(number, forKey: .number)
            try c.encode(version, forKey: .version)
        case let .manual(title, description, referenceUrl):
            try c.encode("manual", forKey: .kind)
            try c.encode(title, forKey: .title)
            try c.encode(description, forKey: .description)
            try c.encodeIfPresent(referenceUrl, forKey: .referenceUrl)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        switch try c.decode(String.self, forKey: .kind) {
        case "github":
            self = .github(sourceId: try c.decode(String.self, forKey: .sourceId),
                           number: try c.decode(Int.self, forKey: .number),
                           version: try c.decode(String.self, forKey: .version))
        case "manual":
            self = .manual(title: try c.decode(String.self, forKey: .title),
                           description: try c.decode(String.self, forKey: .description),
                           referenceUrl: try c.decodeIfPresent(String.self, forKey: .referenceUrl))
        default:
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "unknown source kind")
        }
    }
}

/// 预览与确认的共同请求体。确认时额外带 `clientMsgId` 与 `textDigest`（`clientMsgId` 为 nil 即预览）。
/// v2 字段（templateVersion、intent、comments、previewVersion）只在 `templateVersion != nil` 时编码：
/// Bridge 对「带了其它 v2 字段却没有 templateVersion」返回 400，所以旧格式必须一个都不带（A2-plan2 §1）。
public struct IssueTaskRequest: Codable, Equatable, Sendable {
    public let targetId: String
    public let destinationVersion: String
    public let source: IssueTaskSourceInput
    public let instructions: String
    public let ackClosed: Bool
    public let clientMsgId: String?
    public let textDigest: String?
    /// nil = 不编码该字段（旧 Bridge / 旧调用）；预览与确认必须同值，否则服务端按语言不同拒绝重投。
    public let templateLanguage: IssueTaskTemplateLanguage?
    public let templateVersion: Int?
    public let intent: IssueTaskIntent?
    public let comments: [IssueTaskCommentRef]
    public let previewVersion: String?

    public init(targetId: String, destinationVersion: String, source: IssueTaskSourceInput, instructions: String,
                ackClosed: Bool, clientMsgId: String? = nil, textDigest: String? = nil, templateLanguage: IssueTaskTemplateLanguage? = nil,
                templateVersion: Int? = nil, intent: IssueTaskIntent? = nil, comments: [IssueTaskCommentRef] = [], previewVersion: String? = nil) {
        self.targetId = targetId; self.destinationVersion = destinationVersion; self.source = source
        self.instructions = instructions; self.ackClosed = ackClosed; self.clientMsgId = clientMsgId; self.textDigest = textDigest
        self.templateLanguage = templateLanguage
        self.templateVersion = templateVersion; self.intent = intent; self.comments = comments; self.previewVersion = previewVersion
    }

    enum Keys: String, CodingKey {
        case targetId, destinationVersion, source, instructions, ackClosed, clientMsgId, textDigest, templateLanguage
        case templateVersion, intent, comments, previewVersion
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(targetId, forKey: .targetId)
        try c.encode(destinationVersion, forKey: .destinationVersion)
        try c.encode(source, forKey: .source)
        try c.encode(instructions, forKey: .instructions)
        try c.encode(ackClosed, forKey: .ackClosed)
        try c.encodeIfPresent(clientMsgId, forKey: .clientMsgId)
        try c.encodeIfPresent(textDigest, forKey: .textDigest)
        try c.encodeIfPresent(templateLanguage, forKey: .templateLanguage)
        if let templateVersion {
            try c.encode(templateVersion, forKey: .templateVersion)
            try c.encodeIfPresent(intent, forKey: .intent)
            // manual 来源不能带 comments（即使是空数组也不行），空的 GitHub 评论列表也不编码。
            if case .github = source, !comments.isEmpty { try c.encode(comments, forKey: .comments) }
            try c.encodeIfPresent(previewVersion, forKey: .previewVersion)
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        targetId = try c.decode(String.self, forKey: .targetId)
        destinationVersion = try c.decode(String.self, forKey: .destinationVersion)
        source = try c.decode(IssueTaskSourceInput.self, forKey: .source)
        instructions = try c.decode(String.self, forKey: .instructions)
        ackClosed = try c.decode(Bool.self, forKey: .ackClosed)
        clientMsgId = try c.decodeIfPresent(String.self, forKey: .clientMsgId)
        textDigest = try c.decodeIfPresent(String.self, forKey: .textDigest)
        templateLanguage = try c.decodeIfPresent(IssueTaskTemplateLanguage.self, forKey: .templateLanguage)
        templateVersion = try c.decodeIfPresent(Int.self, forKey: .templateVersion)
        intent = try c.decodeIfPresent(IssueTaskIntent.self, forKey: .intent)
        comments = try c.decodeIfPresent([IssueTaskCommentRef].self, forKey: .comments) ?? []
        previewVersion = try c.decodeIfPresent(String.self, forKey: .previewVersion)
    }
}

/// 写接口的业务错误（HTTP 非 2xx）。`code` 是 Bridge 的固定错误码；旧 Bridge 没有该路由时为 404 且无码。
public enum IssueTaskError: Error, Equatable, Sendable {
    /// `reason` 只在读取路径出现（Bridge-A 起）。`holderLabel` 的字段名待 B3 冻结：B2 不给，解码时恒为 nil。
    case http(status: Int, code: String?, reason: String? = nil, holderLabel: String? = nil)
    /// 旧 Bridge：options 路由本身 404（没有 issue-task 路由）。只由 options 请求产生，不与 Issue 的合法 404 混淆（A1-187 R3）。
    case unsupported
    public var isUnsupportedBridge: Bool { self == .unsupported }

    /// 把 HTTP 失败映射为 Kit 的错误。options 路由的 404 一律是旧 Bridge；其它路由保留固定错误码。
    public static func failure(status: Int, body: Data, optionsRoute: Bool) -> IssueTaskError {
        if optionsRoute, status == 404 { return .unsupported }
        struct Body: Decodable { let error: String?; let reason: String?; let holderLabel: String? }
        let decoded = try? JSONDecoder().decode(Body.self, from: body)
        return .http(status: status, code: decoded?.error, reason: decoded?.reason, holderLabel: decoded?.holderLabel)
    }
}

public enum IssueTaskRules {
    public static let maxTitleUnits = 200

    /// 与服务端同一口径：UTF-16 码元。
    public static func units(_ s: String) -> Int { s.utf16.count }

    /// 手工需求：标题必填（≤200）；描述必填。
    public static func manualValid(title: String, description: String) -> Bool {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && units(t) <= maxTitleUnits && !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 参考链接只接受 https://github.com/<owner>/<repo>/issues/<n>（与服务端相同的形状；不接受查询、片段、用户信息）。
    public static func validReferenceURL(_ s: String) -> Bool {
        let prefix = "https://github.com/"
        guard s.hasPrefix(prefix) else { return false }
        let parts = s.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[2] == "issues" else { return false }
        let name = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-")
        guard (1...100).contains(parts[0].count), (1...100).contains(parts[1].count),
              parts[0].unicodeScalars.allSatisfy(name.contains), parts[1].unicodeScalars.allSatisfy(name.contains) else { return false }
        let number = parts[3]
        return number.count >= 1 && number.count <= 9 && number.first != "0" && number.allSatisfy(\.isASCII) && number.allSatisfy(\.isNumber)
    }

    /// GitHub 来源能否选择：gh 与允许列表都可用。不可用时整块灰掉（手工需求不受影响）。
    public static func githubAvailable(_ o: IssueTaskOptions) -> Bool { o.github.createSupported }

    /// 来源分段的默认值：GitHub 可用时默认 GitHub，否则默认手工需求（GitHub 分段此时禁用，不能停在它上面）。
    public static func defaultSource(_ o: IssueTaskOptions) -> IssueTaskDraft.Source { githubAvailable(o) ? .github : .manual }

    /// 手工需求能否开始：派发总开关打开且至少有一个可派发的会话。
    public static func manualAvailable(_ o: IssueTaskOptions) -> Bool { o.createSupported && o.targets.contains { $0.usable } }

    /// 确认页主按钮：预览已到且服务端给出了版本。
    public static func canConfirm(preview: IssueTaskPreview?) -> Bool { preview != nil }

    /// 固定文案：来自 Bridge 的错误码。未知码统一为「派发失败」，不回显服务端原文。
    public static func errorCopy(_ error: Error) -> String {
        guard let e = error as? IssueTaskError else { return KitL10n.string("派发失败，消息没有发出。") }
        if e.isUnsupportedBridge { return upgradeCopy }
        guard case let .http(_, code, _, _) = e, let code else { return KitL10n.string("派发失败，消息没有发出。") }
        return copy(forCode: code)
    }

    /// 解析结果的失败：旧 Bridge、结果未知（不冒充失败）、服务端固定拒绝。
    public static func errorCopy(_ failure: IssueTaskFailure) -> String {
        switch failure {
        case .legacyBridge: return upgradeCopy
        case .unknown: return KitL10n.string("网络结果未知，消息可能已发出。")
        case let .blocked(reason): return reason
        case let .refused(code, _): return code.map(copy(forCode:)) ?? KitL10n.string("派发失败，消息没有发出。")
        }
    }

    /// 当前界面语言对应的模板语言（按资源语言，不看地区或 Accept-Language）。
    public static func templateLanguage(resource: String) -> IssueTaskTemplateLanguage { resource.hasPrefix("en") ? .en : .zh }

    /// 该语言能否在这台 Bridge 上发：能力里有就发；没有能力字段（旧 Bridge）时中文照旧不带字段，英文不降级成中文。
    public enum TemplateDecision: Equatable, Sendable { case send(IssueTaskTemplateLanguage?), needsNewerBridge }
    public static func templateDecision(options: IssueTaskOptions?, resource: String) -> TemplateDecision {
        let lang = templateLanguage(resource: resource)
        if options?.templateLanguages?.contains(lang.rawValue) == true { return .send(lang) }
        return lang == .zh ? .send(nil) : .needsNewerBridge
    }
    public static var templateUpgradeCopy: String { KitL10n.string("英文任务模板需要 Bridge 0.3.11 或更新版本。") }

    static var upgradeCopy: String { KitL10n.string("这台 Bridge 还不支持从 Palmhelm 派发任务，请先升级 Bridge。") }

    static func copy(forCode code: String) -> String {
        switch code {
        case "destination_changed": return KitL10n.string("执行会话已变化，请重新选择。")
        case "target_unavailable": return KitL10n.string("这个执行会话现在不可用，请换一个。")
        case "direct_not_available": return KitL10n.string("这个会话只支持原生会话，暂不能派发。")
        case "owner_only": return KitL10n.string("kit.handoff.no_dispatch.full", default: "交接会话不接收派发。")
        case "not_observed": return KitL10n.string("kit.session.not_found.full", default: "没有在 Mac 上找到这个会话。")
        case "preview_changed": return KitL10n.string("需求内容已变化，请重新预览后再确认。")
        case "source_changed": return KitL10n.string("Issue 已更新，请重新预览后再确认。")
        case "closed_unacknowledged": return KitL10n.string("这个 Issue 已关闭，请先确认仍要处理。")
        case "idempotency_conflict": return KitL10n.string("这条请求的内容已变化，请返回重新预览后发送。")
        case "content_blocked": return KitL10n.string("内容含有敏感信息，无法派发。请删去相关内容后重试。")
        case "prompt_too_large": return KitL10n.string("内容超过 8000 字符上限，请精简后再试；不会自动截断。")
        case "device_paused": return KitL10n.string("此设备已暂停接收任务。")
        case "read_only": return KitL10n.string("此设备只有查看权限，不能派发任务。")
        case "dispatch_disabled": return KitL10n.string("Mac 上的 Bridge 没有开启派发。")
        case "busy": return KitL10n.string("GitHub 读取繁忙，请稍后再试。")
        case "source_unavailable": return KitL10n.string("暂时无法读取 GitHub，请稍后再试。")
        case "not_found": return KitL10n.string("找不到这个 Issue，或它不在允许的来源仓库里。")
        case "shutting_down": return KitL10n.string("Bridge 正在停止，请稍后再试。")
        case "unauthorized": return KitL10n.string("连接已失效，请重新配对。")
        case "stale_request": return KitL10n.string("Issue、评论、模板或会话已变化，这条请求没有派发。请重新预览后再确认。")
        case "receipt_expired": return KitL10n.string("这条请求已经受理过，回执已过期（超过 30 天）。")
        case "issue_claimed": return KitL10n.string("这个 Issue 已被其他会话领取。")
        case "claim_changed": return KitL10n.string("领取状态已变化，请刷新后再试。")
        case "claim_check_busy": return KitL10n.string("正在核对这个领取，请稍后再试。")
        case "github_source_management_required": return KitL10n.string("这台设备还不能管理 GitHub 来源。")
        default: return KitL10n.string("派发失败，消息没有发出。")
        }
    }

    /// 已被领取：带持有者名称时显示名称（持有者名 B3 才提供），否则用无名版本。
    public static func issueClaimedCopy(holderLabel: String?) -> String {
        guard let name = holderLabel, !name.isEmpty else { return copy(forCode: "issue_claimed") }
        return KitL10n.format("这个 Issue 已被「%@」领取。", name)
    }

    /// 领取接口的固定文案（K2b 接线；not_found 只在领取接口上使用，通用的 not_found 不变）。
    public static func claimCopy(forCode code: String) -> String {
        switch code {
        case "not_found": KitL10n.string("找不到这个领取，可能已经释放。")
        case "claim_changed": KitL10n.string("领取状态已变化，请刷新后再试。")
        case "claim_check_busy": KitL10n.string("正在核对这个领取，请稍后再试。")
        case "source_changed": KitL10n.string("来源或账号已变化，请刷新后再核对。")
        // 客户端自身判定：旧 Bridge 没有领取路由（OutcomeMapper 的 .unsupported）。
        case "bridge_unsupported": KitL10n.string("这台 Bridge 还不支持领取，请升级 Bridge。")
        case "github_source_management_required", "read_only", "device_paused", "busy", "source_unavailable", "shutting_down", "unauthorized":
            copy(forCode: code)
        // 其余码（400、500 或未知）不借用派发语境的文案。
        default: KitL10n.string("领取失败，请刷新后再试。")
        }
    }

    // MARK: K2b 能力位（H1）：只认 templateVersion == 1；intents 与 Kit 的顺序取交集，交集为空回落 implement。

    public static func dispatchV2(_ o: IssueTaskOptions?) -> Bool { o?.issueDispatchV2?.templateVersion == 1 }

    /// v2：能力位声明且 Kit 认识的意图（保持 Kit 顺序），可能为空——空集时 draft.readyForPreview 也不允许预览，两者一致。
    /// v1：只有 implement。
    public static func intents(_ o: IssueTaskOptions?) -> [IssueTaskIntent] {
        guard dispatchV2(o), let cap = o?.issueDispatchV2 else { return [.implement] }
        let declared = Set(cap.intents)
        return IssueTaskIntent.allCases.filter { declared.contains($0.rawValue) }
    }

    /// 领取支持需要能力位与详情字段共同成立（Q1）；这里只判能力位。
    public static func claimsSupported(_ o: IssueTaskOptions?) -> Bool { o?.issueDispatchV2?.claims == true && dispatchV2(o) }

    public static func historySupported(_ o: IssueTaskOptions?) -> Bool { o?.issueDispatchV2?.history == true && dispatchV2(o) }

    /// 413：带了评论时单独提示，说明是评论导致超限（不自动截断）。
    public static func tooLargeCopy(hasComments: Bool) -> String {
        hasComments ? KitL10n.string("加上选中的评论后超过 8000 字符上限。请取消勾选部分评论或精简补充；不会自动截断。") : copy(forCode: "prompt_too_large")
    }

    /// 来源增删的失败文案。`source_changed` 在这里指来源清单已变化，与派发预览的 `source_changed` 含义不同，所以不放进 `copy(forCode:)`。
    public static func sourceRemovalCopy(forCode code: String?) -> String {
        if code == "source_changed" { return KitL10n.string("来源清单已变化，请刷新后重试。") }
        return code.map(copy(forCode:)) ?? KitL10n.string("派发失败，消息没有发出。")
    }

    /// gh 不可用时的固定说明（只指引到 Mac 终端，不替用户安装或登录）。
    public static func githubUnavailableCopy(reason: String?) -> String {
        switch reason {
        case "github_unavailable": return KitL10n.string("这台 Mac 上找不到可用的 GitHub CLI（gh），或它尚未登录。请到 Mac 终端执行 gh auth login，完成后再回来。手工需求仍可用。")
        default: return KitL10n.string("GitHub 来源暂不可用。请到 Mac 终端检查 gh 登录状态。手工需求仍可用。")
        }
    }

    /// 目的地不可选时的固定说明（按 Bridge 给出的原因）。
    public static func targetReasonCopy(_ reason: String?) -> String {
        switch reason {
        case "owner_only": return KitL10n.string("kit.handoff.no_dispatch.short", default: "交接会话不接收派发")
        case "direct_not_available": return KitL10n.string("只支持原生会话")
        case "not_observed": return KitL10n.string("kit.session.not_found.short", default: "没有在 Mac 上找到这个会话")
        case "target_unavailable": return KitL10n.string("会话暂不可用（已暂停或配置异常）")
        case "owner_only_session": return KitL10n.string("kit.handoff.no_dispatch.short", default: "交接会话不接收派发")
        default: return KitL10n.string("暂不可派发")
        }
    }
}

/// 意图（A2-plan2 §2.1）：只写进任务要求，不限制会话的权限。
public enum IssueTaskIntent: String, Codable, Sendable, CaseIterable { case implement, analyze, review }

/// 选中的评论在请求里的引用：评论 ID 与其预览时的版本（HMAC，Bridge 重启即失效）。
public struct IssueTaskCommentRef: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let version: String
    public init(id: String, version: String) { self.id = id; self.version = version }
}

/// 勾选评论的结果：添加、移除、达到上限、或评论不可选。
public enum IssueTaskCommentToggle: Equatable, Sendable { case added, removed, limit, notSelectable }

/// 预览过期的原因（A2-plan2 §2.2）：界面据此显示对应的旧正文说明。
public enum IssueTaskDraftField: Sendable, Equatable { case instructions, comments, intent, target, issue, language, other }

/// 派发表单的草稿（只在界面内存中，不落盘）。任何会进入正文的字段变化都会作废已取得的预览，
/// 确认只能用当前预览的 textDigest 与版本（spec §4：预览后的编辑必须重新预览）。
public struct IssueTaskDraft: Equatable, Sendable {
    public enum Source: Equatable, Sendable { case github, manual }

    /// 旧 Bridge 与 v2 的开关：由 options 的 issueDispatchV2 能力位同步（K2a 只解码，接线后生效）。
    public static let maxComments = 10

    public var source: Source = .github { didSet { if oldValue != source { touched(.other) } } }
    public var targetId: String? { didSet { if oldValue != targetId { touched(.target) } } }
    public var destinationVersion: String? { didSet { if oldValue != destinationVersion { touched(.target) } } }
    public var sourceId: String? { didSet { if oldValue != sourceId { issue = nil; comments = []; touched(.issue) } } }
    public var issue: IssueTaskDetail? {
        didSet {
            if oldValue != issue {
                if oldValue?.number != issue?.number { comments = [] }
                touched(.issue)
            }
        }
    }
    public var instructions: String = "" { didSet { if oldValue != instructions { touched(.instructions) } } }
    public var ackClosed: Bool = false { didSet { if oldValue != ackClosed { touched(.other) } } }
    public var title: String = "" { didSet { if oldValue != title { touched(.other) } } }
    public var description: String = "" { didSet { if oldValue != description { touched(.other) } } }
    public var referenceUrl: String = "" { didSet { if oldValue != referenceUrl { touched(.other) } } }
    public var intent: IssueTaskIntent = .implement { didSet { if oldValue != intent { touched(.intent) } } }
    /// 选中的评论，按评论在列表中的先后顺序（不按点选顺序，Q2）。换 sourceId 或换 Issue 编号时清空。
    public private(set) var comments: [IssueTaskCommentRef] = []
    /// 由 options 能力位同步；为 false 时请求按旧格式发（Q1）。只认 templateVersion == 1。
    public private(set) var dispatchV2 = false
    /// 能力位声明的意图集合（v2 下才有值）：选中的意图不在其中则不可预览。
    public private(set) var dispatchIntents: Set<String> = []
    /// 随请求发出的模板语言（预览与确认同源）；只能经 syncTemplateLanguage 设置。
    public private(set) var templateLanguage: IssueTaskTemplateLanguage?
    /// 英文界面遇到旧 Bridge：不预览、不发请求，界面显示升级提示。
    public private(set) var templateNeedsNewerBridge = false
    /// 最近一次预览（只在它与当前草稿一致时可确认）。
    public private(set) var preview: IssueTaskPreview?
    /// 过期的预览：编辑后保留旧正文供显示，标记「已过期」；它不能用于确认。
    public private(set) var expiredPreview: IssueTaskPreview?
    public private(set) var expiredBy: IssueTaskDraftField?

    /// 草稿内容的版本：任何会进入请求或正文的字段变化都递增。异步读取绑定发起时的版本，返回时不一致即丢弃（A1-190 F1）。
    public private(set) var revision = 0

    public init() {}

    public mutating func setPreview(_ p: IssueTaskPreview?) { preview = p }

    /// 选中或取消一条评论。`loaded` 是当前列表中的评论（用于按列表顺序排序）。
    @discardableResult
    public mutating func toggleComment(_ c: IssueTaskComment, in loaded: [IssueTaskComment]) -> IssueTaskCommentToggle {
        guard source == .github else { return .notSelectable }
        if let index = comments.firstIndex(where: { $0.id == c.id }) {
            comments.remove(at: index)
            touched(.comments)
            return .removed
        }
        guard c.canAddToTask, let version = c.version else { return .notSelectable }
        if comments.count >= Self.maxComments { return .limit }
        comments.append(IssueTaskCommentRef(id: c.id, version: version))
        let order = Dictionary(loaded.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        comments.sort { (order[$0.id] ?? Int.max) < (order[$1.id] ?? Int.max) }
        touched(.comments)
        return .added
    }

    /// 由 options 能力位同步：能力从无到有（或反之）会让预览过期。
    public mutating func syncDispatchCapability(_ o: IssueTaskOptions?) {
        let cap = o?.issueDispatchV2
        let v2 = cap?.templateVersion == 1
        let intents: Set<String> = v2 ? Set(cap?.intents ?? []) : []
        guard v2 != dispatchV2 || intents != dispatchIntents else { return }
        dispatchV2 = v2
        dispatchIntents = intents
        touched(.other)
    }

    /// 按服务端最新的评论删掉已经变化或已不存在的选中评论；返回删掉的条数（大于 0 时界面提示）。
    /// `complete` 为假（列表未加载完，或 pager 因上限停止）时，缺失的条目可能在后几页，只删版本已变的；为真（pager 为 .end）才同时删缺失项。
    /// complete 为 true 时，当前页里版本为 nil 的已选评论也会被删除。
    @discardableResult
    public mutating func reconcileComments(_ loaded: [IssueTaskComment], complete: Bool) -> Int {
        let current = Dictionary(loaded.compactMap { c in c.version.map { (c.id, $0) } }, uniquingKeysWith: { a, _ in a })
        let kept = comments.filter { ref in
            if let v = current[ref.id] { return v == ref.version }
            return !complete
        }
        let removed = comments.count - kept.count
        if removed > 0 {
            comments = kept
            touched(.comments)
        }
        return removed
    }

    /// 按当前界面语言与 Bridge 能力更新模板语言；变化即作废预览（旧在途结果随 revision 丢弃）。
    /// `pending`＝有结果未知的提交：它保留原请求、原语言与原 UUID，只能原样重投，此时一律不改草稿。返回是否发生了变化。
    @discardableResult
    public mutating func syncTemplateLanguage(options: IssueTaskOptions?, resource: String, pending: Bool = false) -> Bool {
        guard !pending else { return false }
        let lang: IssueTaskTemplateLanguage?, blocked: Bool
        switch IssueTaskRules.templateDecision(options: options, resource: resource) {
        case let .send(l): lang = l; blocked = false
        case .needsNewerBridge: lang = nil; blocked = true
        }
        guard lang != templateLanguage || blocked != templateNeedsNewerBridge else { return false }
        templateLanguage = lang; templateNeedsNewerBridge = blocked
        touched(.language)
        return true
    }

    /// 采纳一次预览的结果：只有草稿版本仍是发起时的版本才生效；编辑过则丢弃（A1-190 F1）。
    @discardableResult
    public mutating func acceptPreview(_ p: IssueTaskPreview, startedAt revision: Int) -> Bool {
        guard revision == self.revision else { return false }
        preview = p
        expiredPreview = nil
        expiredBy = nil
        return true
    }

    private mutating func touched(_ field: IssueTaskDraftField) {
        expiredPreview = preview ?? expiredPreview
        expiredBy = field
        preview = nil
        revision += 1
    }

    /// 来源是否已准备好预览：GitHub 需要选中 Issue（已关闭还需确认）；手工需要标题与说明，参考链接若填写必须合法。
    /// 旧格式（dispatchV2 为假）不能带意图或评论：这些入口在界面上不出现，这里只是兜底。
    public var readyForPreview: Bool {
        guard !templateNeedsNewerBridge, let targetId, destinationVersion != nil else { return false }
        if !dispatchV2 && (intent != .implement || !comments.isEmpty) { return false }
        if dispatchV2 && !dispatchIntents.contains(intent.rawValue) { return false }
        switch source {
        case .github:
            guard let issue else { return false }
            return !issue.isClosed || ackClosed
        case .manual:
            guard IssueTaskRules.manualValid(title: title, description: description) else { return false }
            return referenceUrl.isEmpty || IssueTaskRules.validReferenceURL(referenceUrl)
        }
    }

    /// 预览请求（不带确认字段）。未就绪返回 nil。旧格式时 v2 字段都不编码，与旧版逐字节相同。
    public func previewRequest() -> IssueTaskRequest? {
        guard readyForPreview, let targetId, let destinationVersion else { return nil }
        return IssueTaskRequest(targetId: targetId, destinationVersion: destinationVersion, source: sourceInput(), instructions: instructions,
                                ackClosed: ackClosed, templateLanguage: templateLanguage,
                                templateVersion: dispatchV2 ? 1 : nil, intent: dispatchV2 ? intent : nil,
                                comments: dispatchV2 ? comments : [])
    }

    /// 确认请求：只在当前预览存在时生成，回传预览的 textDigest 与服务端给出的来源版本。
    /// v2 草稿必须有预览给出的 previewVersion，否则返回 nil。
    public func createRequest(clientMsgId: String) -> IssueTaskRequest? {
        guard let preview, let targetId, let destinationVersion else { return nil }
        if dispatchV2 && preview.previewVersion == nil { return nil }
        return IssueTaskRequest(targetId: targetId, destinationVersion: destinationVersion, source: sourceInput(), instructions: instructions,
                                ackClosed: ackClosed, clientMsgId: clientMsgId, textDigest: preview.textDigest, templateLanguage: templateLanguage,
                                templateVersion: dispatchV2 ? 1 : nil, intent: dispatchV2 ? intent : nil,
                                comments: dispatchV2 ? comments : [],
                                previewVersion: dispatchV2 ? preview.previewVersion : nil)
    }

    private func sourceInput() -> IssueTaskSourceInput {
        switch source {
        case .github:
            return .github(sourceId: sourceId ?? "", number: issue?.number ?? 0, version: issue?.sourceVersion ?? "")
        case .manual:
            return .manual(title: title.trimmingCharacters(in: .whitespacesAndNewlines), description: description,
                           referenceUrl: referenceUrl.isEmpty ? nil : referenceUrl)
        }
    }
}

/// Issue 标签（Bridge-A 起）。颜色为 GitHub 的十六进制字符串，原样显示。
public struct IssueTaskLabel: Decodable, Equatable, Hashable, Sendable {
    public let name: String
    public let color: String
}

/// 列表的状态筛选（只读开放与已关闭）。rawValue 即请求参数值。
public enum IssueTaskIssueState: String, Sendable { case open, closed }

/// `GET .../comments?cursor=`：一页评论。`nextCursor` 为 nil 表示没有可续的游标。
public struct IssueTaskCommentPage: Decodable, Equatable, Sendable {
    public let items: [IssueTaskComment]
    public let hasMore: Bool
    public let nextCursor: String?
}

public struct IssueTaskComment: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let author: String
    public let body: String
    public let createdAt: String
    public let updatedAt: String
    public let url: String?
    public let attachments: [IssueTaskAttachment]
    public let selectable: Bool
    /// 敏感、不可用或过长时 Bridge 给出的占位标记：sensitive / unavailable / too_large。
    public var placeholder: String? = nil
    /// 评论版本（B2）：只有正文合格（非占位且非空）时才给；用于勾选加入正文（A2-plan2 §1）。
    public var version: String? = nil
    /// 能加入任务正文：可选、非占位、且带版本。
    public var canAddToTask: Bool { selectable && placeholder == nil && version != nil }
    /// 占位评论只显示本地化固定文案，不使用 Bridge 给出的中文占位原文。
    public var displayBody: String { placeholder.map(IssueTaskCopy.commentPlaceholder) ?? body }
    public var isPlaceholder: Bool { placeholder != nil }
}

public struct IssueTaskAttachment: Decodable, Equatable, Sendable { public let url: String }

/// options 的查询参数；全为默认值时与旧请求逐字相同。
public struct IssueTaskOptionsQuery: Equatable, Sendable {
    public var recheck = false
    public var sourceId: String? = nil
    public var discover = false
    public init(recheck: Bool = false, sourceId: String? = nil, discover: Bool = false) {
        self.recheck = recheck
        self.sourceId = sourceId
        self.discover = discover
    }
}

/// `POST /v1/issue-tasks/github/sources` 与 `DELETE .../{sourceId}?generation=` 的应答（Q7）。
/// 添加时带回 `source`；删除时带回 `removed`。两者都带 `sourceGeneration`（字符串）。
public struct IssueTaskSourceResult: Decodable, Equatable, Sendable {
    public struct Source: Decodable, Equatable, Hashable, Sendable {
        public let sourceId: String
        public let repo: String
        public let generation: String
    }
    public let source: Source?
    public let removed: Bool?
    public let sourceGeneration: String
}

/// v2 派发的固定文案（A2-plan2 §5.2、§5.3、§5.5 与 delta §3）。界面只调用这些函数，不自己拼字符串。
public enum IssueTaskDispatchCopy {
    public static var v2CreateDisabled: String { KitL10n.string("此版本暂不能发送新版派发。") }
    public static var intentUnavailable: String { KitL10n.string("当前意图已不可用，请重新选择") }
    public static var draftNeedsLegacyRestart: String { KitL10n.string("这份草稿用了新版功能，请重新开始旧格式草稿") }
    public static var restartDraft: String { KitL10n.string("重新开始") }
    public static var reloadSelectedComments: String { KitL10n.string("请先重新读取已选评论，或重选评论。") }
    public static var budgetLoadedOnly: String { KitL10n.string("（仅含已加载评论）") }
    public static var budgetCommentsNotLoaded: String { KitL10n.string("评论未加载，估算不完整") }
    public static var previewEvidenceChanged: String { KitL10n.string("所选会话或来源已变化，请重新预览。") }
    public static var sourceChangedReselect: String { KitL10n.string("来源已变化，请重新选择 Issue。") }
    private static func t(_ key: String) -> String { KitL10n.string(key) }

    // §5.2 意图
    public static var intentSectionTitle: String { t("意图") }
    public static func intentName(_ intent: IssueTaskIntent) -> String {
        switch intent {
        case .implement: return t("实现")
        case .analyze: return t("分析")
        case .review: return t("评审")
        }
    }
    public static func intentSummary(_ intent: IssueTaskIntent) -> String {
        switch intent {
        case .implement: return t("按 Issue 实现并验证")
        case .analyze: return t("只分析，不修改代码")
        case .review: return t("只评审，不修改代码")
        }
    }
    /// 建议补充文本：只在用户点「应用建议」时填入（Q5）。
    public static func intentSuggestion(_ intent: IssueTaskIntent) -> String {
        switch intent {
        case .implement: return t("完成后说明改动范围和验证结果。")
        case .analyze: return t("说明结论的依据，列出还需要确认的问题。")
        case .review: return t("按严重程度列出问题，并给出修改建议。")
        }
    }
    public static var intentNote: String { t("意图只写进任务要求，不限制会话的权限。") }
    public static var applySuggestion: String { t("应用建议") }
    public static var upgradeForV2: String { t("这台 Bridge 还不支持意图、评论和领取，请升级 Bridge。") }

    // §5.3 预览过期与评论勾选
    public static var expiredTitle: String { t("预览已过期") }
    public static var regeneratePreview: String { t("重新生成预览") }
    public static func expiredText(_ field: IssueTaskDraftField) -> String {
        switch field {
        case .instructions: return t("补充已修改，下面的正文是旧的。")
        case .comments: return t("选中的评论已变化，下面的正文是旧的。")
        case .intent: return t("意图已变化，下面的正文是旧的。")
        case .target: return t("执行会话已变化，下面的正文是旧的。")
        case .issue: return t("Issue 已变化，下面的正文是旧的。")
        case .language: return t("模板语言已变化，下面的正文是旧的。")
        case .other: return t("内容已变化，下面的正文是旧的。")
        }
    }
    public static var addToTask: String { t("加入任务正文") }
    public static func selectedCount(_ n: Int) -> String { KitL10n.format("已选 %lld 条评论加入正文", n) }
    public static var maxCommentsCopy: String { t("最多选 10 条评论。") }
    public static var notSelectableCopy: String { t("这条评论不能加入正文。") }
    public static func budget(_ units: Int) -> String { KitL10n.format("补充与评论约 %lld / 8000 字符", units) }
    /// 评论有更新、被移除了若干条选中评论（reconcileComments 的结果）。
    public static func commentsRemoved(_ n: Int) -> String { KitL10n.format("选中的评论有更新，已移除 %lld 条，请重新勾选。", n) }

    // §5.5 待核对提交
    public static var pendingTitle: String { t("有一条结果不明的派发") }
    public static var resubmit: String { t("按原请求重新提交") }
    public static var resubmitNote: String { t("重新提交会使用原请求和原编号；如果之前已受理，只会返回原来的结果。") }
    public static var unknownNote: String { t("无法确认上次派发是否已受理，请到会话里查看。") }
    public static var refusedTitle: String { t("Bridge 已拒绝这条请求。") }
    public static var refusedNote: String { t("这条请求没有受理，内容已变化。请重新预览后再派发。") }
    public static var discard: String { t("放弃这条提交") }
    public static var discardWarning: String { t("如果之前的请求仍在处理，放弃后再派发可能会重复。") }
}
