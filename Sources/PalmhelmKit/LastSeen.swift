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

    public init(id: String, title: String, preview: String? = nil, lastT: Int? = nil, pinned: Bool = false,
                badgeRole: String? = nil, badgeKind: String? = nil, badgeText: String? = nil, badgeColorSource: String? = nil,
                identityLine: String? = nil, identityCompact: String? = nil, location: String? = nil, branch: String? = nil,
                modelShort: String? = nil, modelAccessibility: String? = nil) {
        self.id = id; self.title = title; self.preview = preview; self.lastT = lastT; self.pinned = pinned
        self.badgeRole = badgeRole; self.badgeKind = badgeKind; self.badgeText = badgeText; self.badgeColorSource = badgeColorSource
        self.identityLine = identityLine; self.identityCompact = identityCompact; self.location = location; self.branch = branch
        self.modelShort = modelShort; self.modelAccessibility = modelAccessibility
    }
}

/// 分组的显示顺序：只记 key 与行 id 顺序。
public struct LastSeenSection: Codable, Sendable, Equatable {
    public var key: String
    public var rowIds: [String]
    public init(key: String, rowIds: [String]) { self.key = key; self.rowIds = rowIds }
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

    public init(bridgeId: String?, savedAt: Date, sections: [LastSeenSection] = [], rows: [LastSeenListRow] = [],
                historical: [LastSeenTitle] = [], archived: [LastSeenTitle] = []) {
        self.schema = Self.currentSchema; self.bridgeId = bridgeId; self.savedAt = savedAt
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
