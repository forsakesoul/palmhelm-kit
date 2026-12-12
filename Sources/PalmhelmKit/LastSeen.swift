import CryptoKit
import Foundation

// 冷启动先显示上次内容（#202）的落盘 DTO 与淘汰规则。只含展示字段：
// 不含审批、收件箱请求、TargetSummary、动作位 / 选中位和 scope 字符串；解码后的行不携带任何可操作信息。

public struct LastSeenListRow: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var preview: String?
    public var lastT: Int?
    public var pinned: Bool
    /// 徽章只画角色与种类（Mac 另有徽章文字与色源）。
    public var badgeRole: String?
    public var badgeKind: String?
    public var badgeText: String?
    public var badgeColorSource: String?
    public var identityLine: String?
    public var identityCompact: String?
    /// iPhone 的 location / Mac 的 place。
    public var location: String?
    public var branch: String?
    public var modelShort: String?
    public var modelAccessibility: String?
    /// 线程标题（对话名）；可选，旧文件没有它。写盘时 Mac 才有 TargetSummary 可算。
    public var conversationTitle: String?

    public init(id: String, title: String, preview: String? = nil, lastT: Int? = nil, pinned: Bool = false,
                badgeRole: String? = nil, badgeKind: String? = nil, badgeText: String? = nil, badgeColorSource: String? = nil,
                identityLine: String? = nil, identityCompact: String? = nil, location: String? = nil, branch: String? = nil,
                modelShort: String? = nil, modelAccessibility: String? = nil, conversationTitle: String? = nil) {
        self.id = id; self.title = title; self.preview = preview; self.lastT = lastT; self.pinned = pinned
        self.badgeRole = badgeRole; self.badgeKind = badgeKind; self.badgeText = badgeText; self.badgeColorSource = badgeColorSource
        self.identityLine = identityLine; self.identityCompact = identityCompact; self.location = location; self.branch = branch
        self.modelShort = modelShort; self.modelAccessibility = modelAccessibility; self.conversationTitle = conversationTitle
    }
}

/// 分组的显示顺序：只记 key 与行 id 顺序。
public struct LastSeenSection: Codable, Sendable, Equatable {
    public var key: String
    public var rowIds: [String]
    /// 分组标题；可选，旧文件没有它（恢复端回落到自己的推导）。
    public var title: String?
    public init(key: String, rowIds: [String], title: String? = nil) { self.key = key; self.rowIds = rowIds; self.title = title }
}

/// 已不在登记表中的历史目标 / 已归档会话：只有标题。
public struct LastSeenTitle: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public init(id: String, title: String) { self.id = id; self.title = title }
}

public struct LastSeenList: Codable, Sendable, Equatable {
    /// 当前写入的版本。解码遇到更高版本一律当未命中（旧 App 不猜新格式）。
    public static let currentSchema = 1

    public var schema: Int
    /// 写入时的 Bridge 身份；首个 state 到达时与实际 bridge.id 不符，就丢弃显示并清掉这个 key。
    public var bridgeId: String?
    public var savedAt: Date
    public var sections: [LastSeenSection]
    public var rows: [LastSeenListRow]
    public var historical: [LastSeenTitle]
    public var archived: [LastSeenTitle]
    /// 写入时的视角原始值（两端各自解释）；只用作恢复期的显示覆盖，不得写回用户的视角偏好。可选，不升 schema。
    public var lens: String?

    public init(bridgeId: String?, savedAt: Date, sections: [LastSeenSection] = [], rows: [LastSeenListRow] = [],
                historical: [LastSeenTitle] = [], archived: [LastSeenTitle] = [], lens: String? = nil) {
        self.schema = Self.currentSchema; self.bridgeId = bridgeId; self.savedAt = savedAt; self.lens = lens
        self.sections = sections; self.rows = rows; self.historical = historical; self.archived = archived
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970
        return try e.encode(self)
    }

    /// 损坏、非 JSON 或 schema 高于当前版本都返回 nil（按未命中处理，不抛错、不日志内容）。
    public static func decode(_ data: Data) -> LastSeenList? {
        struct Header: Decodable { var schema: Int }
        guard let h = try? JSONDecoder().decode(Header.self, from: data), h.schema <= currentSchema else { return nil }
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        return try? d.decode(LastSeenList.self, from: data)
    }
}

/// 落盘目录的淘汰决策（纯函数）：最近使用最旧的先删，直到条数与总字节都不超上限。
public enum LastSeenEviction {
    public static let maxCount = 20
    public static let maxBytes = 8 << 20

    public static func plan(files: [(name: String, bytes: Int, modified: Date)], maxCount: Int = LastSeenEviction.maxCount, maxBytes: Int = LastSeenEviction.maxBytes) -> [String] {
        // 最旧在前；同时间戳按文件名排，结果与输入顺序无关。
        let oldestFirst = files.sorted { $0.modified != $1.modified ? $0.modified < $1.modified : $0.name < $1.name }
        var count = oldestFirst.count
        var bytes = oldestFirst.reduce(0) { $0 + max(0, $1.bytes) }
        var out: [String] = []
        for f in oldestFirst where count > maxCount || bytes > maxBytes {
            out.append(f.name); count -= 1; bytes -= max(0, f.bytes)
        }
        return out
    }
}

/// 单个会话最新一页正文的落盘文件（两端同格式，schema 恒为 1）。
public struct LastSeenTranscript: Codable, Sendable, Equatable {
    public static let currentSchema = 1

    public var schema: Int
    public var targetId: String
    /// 写入时的 Bridge 身份：读取按它匹配（同端点换了 Bridge 不会读到别人的正文）。
    public var bridgeId: String?
    public var savedAt: Date
    public var items: [TranscriptItem]

    public init(targetId: String, bridgeId: String?, savedAt: Date, items: [TranscriptItem]) {
        self.schema = Self.currentSchema; self.targetId = targetId; self.bridgeId = bridgeId; self.savedAt = savedAt; self.items = items
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder(); e.dateEncodingStrategy = .secondsSince1970
        return try e.encode(self)
    }

    /// 损坏、非 JSON、schema 高于当前版本或 targetId 不符都返回 nil（按未命中处理）。
    public static func decode(_ data: Data, expectTargetId: String) -> LastSeenTranscript? {
        struct Header: Decodable { var schema: Int }
        guard let h = try? JSONDecoder().decode(Header.self, from: data), h.schema <= currentSchema else { return nil }
        let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
        guard let t = try? d.decode(LastSeenTranscript.self, from: data), t.targetId == expectTargetId else { return nil }
        return t
    }

    /// 可落盘的最新一页：只在正文可读、跟随最新（没有定位、没有更新的页）且非空时返回，只取末 `limit` 条，
    /// 去掉回执关联与续读令牌（它们只对当时的会话代次有效）。
    public static func page(from thread: TranscriptThread, limit: Int) -> [TranscriptItem]? {
        guard thread.status == .ok, thread.pinnedHit == nil, !thread.hasNewer, !thread.items.isEmpty, limit > 0 else { return nil }
        return thread.items.suffix(limit).map { item in var x = item; x.receipt = nil; x.continuation = nil; return x }
    }
}

public enum LastSeenPaths {
    /// 正文文件名：目标 id 的 SHA-256 前 16 字节十六进制 + `.json`（两端相同）。
    public static func transcriptName(_ targetId: String) -> String {
        SHA256.hash(data: Data(targetId.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() + ".json"
    }
}

/// 恢复期的 Bridge 身份判定（纯函数）。nil 与 nil 相等（旧 Bridge 没有 id）；没有实时 state 也没有恢复的列表时不恢复。
public enum LastSeenExpectation: Sendable, Equatable {
    case skip
    case expect(String?)
}

public enum LastSeenRestore {
    public static func expectation(stateBridgeId: String?, hasState: Bool, listBridgeId: String?, hasList: Bool) -> LastSeenExpectation {
        if hasState { return .expect(stateBridgeId) }
        if hasList { return .expect(listBridgeId) }
        return .skip
    }

    public static func accepts(fileBridgeId: String?, _ expectation: LastSeenExpectation) -> Bool {
        guard case .expect(let id) = expectation else { return false }
        return fileBridgeId == id
    }

    public enum FirstState: Sendable, Equatable { case keep, dropAndWipe }

    /// 首个 state 到达：恢复的列表记录的身份与实际不符 → 丢弃显示并清盘；相符 → 继续显示到实时快照发布。
    public static func onFirstState(listBridgeId: String?, live: String?) -> FirstState {
        listBridgeId == live ? .keep : .dropAndWipe
    }
}

/// 行淡入（两端共用，不带角色：各端自己的显现规则在调用点叠加）。只有追加在“当前列表最后一个已知行”之后的真正新行淡入。
public enum LastSeenFade {
    /// `baseline == nil`：还没有确认过，所有行都算已知；空集合：确认过但没有任何行。返回最后一个已知行的下标（按完整 items 的顺序）。
    public static func lastKnownIndex(ids: [String], baseline: Set<String>?) -> Int? {
        guard let baseline else { return ids.indices.last }
        return ids.lastIndex(where: baseline.contains)
    }

    public static func isKnown(_ id: String, baseline: Set<String>?) -> Bool { baseline.map { $0.contains(id) } ?? true }

    /// 没有已知行（首次内容、快照整体换了 id、空基线）时不淡入：此时无法把前插的历史行与新尾部区分开，宁可少一次动画。
    public static func fades(settled: Bool, known: Bool, index: Int, lastKnownIndex: Int?) -> Bool {
        guard let lastKnownIndex else { return false }
        return settled && !known && index > lastKnownIndex
    }
}

/// 恢复显示期间的提示（不带视角：哪个视角显示它是调用点的界面细节）。
public enum LastSeenBanner {
    public enum Text: Sendable, Equatable { case updating, stale }

    public static func text(restoredShown: Bool, link: TranscriptLink) -> Text? {
        guard restoredShown else { return nil }
        switch link {
        case .connecting: return .updating
        case .disconnected: return .stale
        case .connected: return nil
        }
    }
}
