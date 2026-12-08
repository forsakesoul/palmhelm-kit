import Foundation

// #135：从 iPhone 新建会话。Kit 只做契约（DTO、请求形状）、固定错误映射、纯规则与固定文案；
// 选择界面在两端。Bridge 是唯一的权威：字段与原因取值以 Bridge 的 internal/api/launch.go 与 internal/serve/launch.go 为准。
// 未知的 state / reason 解码为 `.unknown`，不让解码失败（CONTRIBUTING.md：缺失或未知值保持旧行为）。

public enum SessionLaunchPath {
    public static let launchOptions = "/v1/launch-options"
    public static let sessions = "/v1/sessions"
}

/// `GET /v1/launch-options`。agents 是 Bridge 写死的 kind 表；dirs 只来自实时 herdr 快照。
public struct LaunchOptions: Decodable, Equatable, Sendable {
    public let agents: [LaunchAgent]
    public let dirs: [LaunchDir]
}

public struct LaunchAgent: Decodable, Equatable, Sendable {
    public let kind: String
    /// PATH 查找的提示，不是闸门（Bridge 的 PATH 可能比用户 shell 短）。
    public let available: Bool
    /// transcript 与钩子两张表都支持。
    public let fullSupport: Bool
    /// 模型清单；不选模型即使用 agent 默认。
    public let models: [LaunchModel]
}

public struct LaunchModel: Decodable, Equatable, Sendable {
    public let id: String
    public let efforts: [String]
}

/// 目录的来源（#261）：`active` 是实时 Herdr 快照里有 agent 的工作区目录，`favorite` 是 Mac 上配置的常用目录。
public enum LaunchDirSource: String, Equatable, Sendable {
    case active, favorite
}

public struct LaunchDir: Decodable, Equatable, Sendable {
    public let path: String
    public let workspace: String
    /// 三个可选字段来自 #261 之后的 Bridge；缺失（旧 Bridge）或未知的 source 都按「正在使用」的平铺列表处理。
    public let source: LaunchDirSource?
    /// 这个目录已经有工作区。常用目录没有工作区时为 false，启动会新建一个。
    public let open: Bool?
    /// 磁盘上已不是目录（只会出现在常用目录）：启动会得到 400 dir_missing。
    public let missing: Bool?

    public init(path: String, workspace: String, source: LaunchDirSource? = nil, open: Bool? = nil, missing: Bool? = nil) {
        self.path = path; self.workspace = workspace; self.source = source; self.open = open; self.missing = missing
    }

    enum CodingKeys: String, CodingKey { case path, workspace, source, open, missing }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        workspace = try c.decode(String.self, forKey: .workspace)
        source = try c.decodeIfPresent(String.self, forKey: .source).flatMap(LaunchDirSource.init(rawValue:))
        open = try c.decodeIfPresent(Bool.self, forKey: .open)
        missing = try c.decodeIfPresent(Bool.self, forKey: .missing)
    }
}

/// `POST /v1/sessions` 的请求。clientRequestId 由调用方生成，并在重试与轮询时沿用；同一个 id 再次提交即为查询。
public struct SessionLaunchRequest: Encodable, Equatable, Sendable {
    public let kind: String
    public let dir: String
    /// nil 时不编码该键（使用 agent 默认）。
    public let model: String?
    public let effort: String?
    public let clientRequestId: String

    public init(kind: String, dir: String, model: String? = nil, effort: String? = nil, clientRequestId: String) {
        self.kind = kind
        self.dir = dir
        self.model = model
        self.effort = effort
        self.clientRequestId = clientRequestId
    }

    enum CodingKeys: String, CodingKey { case kind, dir, model, effort, clientRequestId }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(kind, forKey: .kind)
        try c.encode(dir, forKey: .dir)
        try c.encodeIfPresent(model, forKey: .model)
        try c.encodeIfPresent(effort, forKey: .effort)
        try c.encode(clientRequestId, forKey: .clientRequestId)
    }
}

/// 启动状态。`.starting` 表示已受理、后台启动中；`.ready` 表示 agent 已就绪（targetId 可能要等 /v1/state 登记）。
public enum SessionLaunchState: String, Equatable, Sendable, CaseIterable {
    case starting, ready, failed, unknown
}

/// 失败原因的固定枚举（Bridge 的 reason）。`.unknown` 兜底，遇到新原因不让解码失败。
public enum SessionLaunchReason: String, Equatable, Sendable, CaseIterable {
    case shellNotReady = "shell_not_ready"
    case startTimeout = "start_timeout"
    case agentNotFound = "agent_not_found"
    case herdrUnavailable = "herdr_unavailable"
    case startFailed = "start_failed"
    case revoked
    case paused
    case stopping
    case unknown
}

/// `POST /v1/sessions` 与同键查询的应答。
public struct SessionLaunchStatus: Decodable, Equatable, Sendable {
    public let state: SessionLaunchState
    public let reason: SessionLaunchReason?
    public let targetId: String?

    enum CodingKeys: String, CodingKey { case state, reason, targetId }

    public init(state: SessionLaunchState, reason: SessionLaunchReason?, targetId: String?) {
        self.state = state
        self.reason = reason
        self.targetId = targetId
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawState = try c.decode(String.self, forKey: .state)
        state = SessionLaunchState(rawValue: rawState) ?? .unknown
        if let raw = try c.decodeIfPresent(String.self, forKey: .reason) {
            reason = SessionLaunchReason(rawValue: raw) ?? .unknown
        } else {
            reason = nil
        }
        targetId = try c.decodeIfPresent(String.self, forKey: .targetId)
    }
}

/// 新建会话的 HTTP 失败。保留状态码与 Bridge 的固定错误码。
public enum SessionLaunchError: Error, Equatable, Sendable {
    case unauthorized
    /// 403 read_only：设备是只读的。
    case readOnlyDevice
    /// 409 read_only：Bridge 进程是只读模式（没有写宿主）。
    case readOnlyBridge
    /// 409 device_paused：设备已暂停。
    case devicePaused
    case badRequest
    /// 400 dir_missing（#261）：常用目录在电脑上已被删除，Bridge 没有新建工作区。
    case dirMissing
    /// 404：Bridge 不支持（版本过旧，或只读进程的 GET）。iPhone 据此隐藏入口或给出说明。
    case unsupportedBridge
    case http(status: Int, code: String?)

    public static func failure(status: Int, body: Data) -> SessionLaunchError {
        struct Body: Decodable { let error: String? }
        let code = (try? JSONDecoder().decode(Body.self, from: body))?.error
        switch (status, code) {
        case (401, _): return .unauthorized
        case (403, "read_only"): return .readOnlyDevice
        case (409, "device_paused"): return .devicePaused
        case (409, "read_only"): return .readOnlyBridge
        case (400, "dir_missing"): return .dirMissing
        case (400, _): return .badRequest
        case (404, _): return .unsupportedBridge
        default: return .http(status: status, code: code)
        }
    }
}

/// 界面共用的纯规则：轮询期限与登记宽限。两端只负责展示。
public enum SessionLaunchRules {
    /// iPhone 从 POST 起最多轮询这么久（秒）；超过即显示“启动超时”。
    public static let pollDeadline: TimeInterval = 75
    /// ready 之后等 targetId 出现在 /v1/state 的最长时间（秒）。必须大于 Bridge Discover 的 15 秒周期。
    public static let registerGrace: TimeInterval = 20
}

/// 固定文案：开头先写结果，再写下一步。中英两份在 Localizable.xcstrings 中。
public enum SessionLaunchCopy {
    public static func message(for reason: SessionLaunchReason) -> String {
        switch reason {
        case .shellNotReady: return KitL10n.string("电脑上的终端还没准备好，请稍后再试。")
        case .startTimeout: return KitL10n.string("agent 没有在限定时间内启动完成，请稍后再试。")
        case .agentNotFound: return KitL10n.string("没有找到这个 agent，请确认电脑上已安装。")
        case .herdrUnavailable: return KitL10n.string("连不上 Mac 上的 herdr，请确认它在运行后再试。")
        case .startFailed: return KitL10n.string("启动失败，请稍后重试。")
        case .revoked: return KitL10n.string("这台设备的权限已变化，无法新建会话。请重新检查设备权限。")
        case .paused: return KitL10n.string("这台设备已暂停，无法新建会话。请在 Mac 上恢复它。")
        case .stopping: return KitL10n.string("Bridge 正在停止，无法新建会话。请稍后再试。")
        case .unknown: return KitL10n.string("启动没有完成，请稍后再试。")
        }
    }

    public static var pollTimeout: String { KitL10n.string("启动超时，请稍后在会话列表里查看。") }
    public static var registerTimeout: String { KitL10n.string("会话已启动，但还没出现在列表里，请稍后刷新。") }

    public static func message(for error: SessionLaunchError) -> String {
        switch error {
        case .unauthorized: return KitL10n.string("授权已失效，请重新配对。")
        case .readOnlyDevice: return KitL10n.string("这台设备是只读的，不能新建会话。请在 Mac 上把它改为可控制。")
        case .readOnlyBridge: return KitL10n.string("这台 Mac 上的 Bridge 是只读模式，不能新建会话。请以写模式运行 Bridge。")
        case .devicePaused: return message(for: .paused)
        case .dirMissing: return LaunchDirGrouping.missingText
        case .badRequest: return KitL10n.string("请求内容不完整或选项不被支持，请检查后再试。")
        case .unsupportedBridge: return KitL10n.string("这台 Mac 的 Bridge 不支持新建会话（版本过旧或为只读模式）。请升级 Bridge，或改用写模式运行。")
        case .http: return KitL10n.string("没能新建会话，请稍后重试。")
        }
    }
}

/// 新建会话选目录时的分组（#261）：「正在使用」与「常用目录」。两端共用这一份规则，界面只负责展示。
public enum LaunchDirGrouping {
    public enum Kind: String, Equatable, Sendable { case active, favorite }

    /// 目录行上的标记。`missing` 的目录不可选。
    public enum Badge: Equatable, Sendable {
        case notOpen
        case missing

        public var text: String {
            switch self {
            case .notOpen: KitL10n.string("未打开 · 将新建工作区")
            case .missing: LaunchDirGrouping.missingText
            }
        }
    }

    public struct Item: Equatable, Sendable, Identifiable {
        public let dir: LaunchDir
        public let badge: Badge?
        public var id: String { dir.path }
        public var selectable: Bool { badge != .missing }
    }

    public struct Section: Equatable, Sendable, Identifiable {
        public let kind: Kind
        public let items: [Item]
        public var id: Kind { kind }
        public var title: String {
            switch kind {
            case .active: KitL10n.string("正在使用")
            case .favorite: KitL10n.string("常用目录")
            }
        }
    }

    public static var missingText: String { KitL10n.string("这个目录在电脑上已不存在") }
    public static var emptyText: String { KitL10n.string("电脑上没有正在使用的目录，也没有配置常用目录。在 Mac 的 设置 → 常用目录 里添加。") }

    /// 分两组，空组省略。`source` 为 favorite 的进「常用目录」，其余（含旧 Bridge 没有该字段）进「正在使用」。
    /// 上次用过的目录排在它所在组的最前，其余保持 Bridge 给的顺序。
    public static func sections(_ dirs: [LaunchDir], lastUsed: String?) -> [Section] {
        func ordered(_ list: [LaunchDir]) -> [LaunchDir] {
            guard let last = lastUsed, let i = list.firstIndex(where: { $0.path == last }) else { return list }
            var out = list
            out.insert(out.remove(at: i), at: 0)
            return out
        }
        func badge(_ d: LaunchDir) -> Badge? {
            guard d.source == .favorite else { return nil }
            if d.missing == true { return .missing }
            return d.open == false ? .notOpen : nil
        }
        let favorite = dirs.filter { $0.source == .favorite }
        let active = dirs.filter { $0.source != .favorite }
        return [(Kind.active, active), (.favorite, favorite)].compactMap { kind, list in
            list.isEmpty ? nil : Section(kind: kind, items: ordered(list).map { Item(dir: $0, badge: badge($0)) })
        }
    }
}
