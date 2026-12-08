import Foundation

// 会话整理的远程一端（#150）：Bridge 是状态权威。这里只解码、合并并描述三个接口的结果；
// 展示位置由 `ArchivePlacement.place` 决定（远程与本机模式共用），本文件不写任何本机整理记录。

/// `GET /v1/archive` 与动作应答里的一条记录。`rev` 是这条记录自己的版本（动作的 baseRev 用它，缺记录为 0）。
public struct ArchiveRemoteRecord: Codable, Sendable, Equatable {
    public var targetId: String
    public var absentSince: Int?
    public var archived: ArchiveReason?
    public var deleted: Bool
    public var rev: Int
    public var title: String?
    public var lastActivity: Int?

    public init(targetId: String, absentSince: Int? = nil, archived: ArchiveReason? = nil, deleted: Bool = false, rev: Int, title: String? = nil, lastActivity: Int? = nil) {
        self.targetId = targetId; self.absentSince = absentSince; self.archived = archived; self.deleted = deleted
        self.rev = rev; self.title = title; self.lastActivity = lastActivity
    }

    private enum CodingKeys: String, CodingKey { case targetId, absentSince, archived, deleted, rev, title, lastActivity }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        targetId = try c.decode(String.self, forKey: .targetId)
        absentSince = try c.decodeIfPresent(Int.self, forKey: .absentSince)
        // 未来可能出现的新归档来源：按「已归档」处理，不让整份列表解码失败。
        archived = try c.decodeIfPresent(String.self, forKey: .archived).map { ArchiveReason(rawValue: $0) ?? .manual }
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        rev = try c.decode(Int.self, forKey: .rev)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        lastActivity = try c.decodeIfPresent(Int.self, forKey: .lastActivity)
    }

    /// 给 `ArchivePlacement.place` 用的形态（lastObserved 属于 Bridge 内部，不下发）。
    public var placementRecord: ArchiveRecord {
        ArchiveRecord(absentSince: absentSince, archived: archived, deleted: deleted, title: title, lastActivity: lastActivity)
    }
}

public struct ArchiveSnapshot: Codable, Sendable, Equatable {
    public var rev: Int
    public var records: [ArchiveRemoteRecord]
    public init(rev: Int, records: [ArchiveRemoteRecord]) { self.rev = rev; self.records = records }
}

/// 客户端持有的远程状态。只接受严格更大的版本（全局与逐条都一样），旧快照、重复帧和乱序应答不会让列表回退。
public struct ArchiveRemoteState: Sendable, Equatable {
    /// nil = 还没成功拉过一次。
    public private(set) var rev: Int?
    public private(set) var records: [String: ArchiveRemoteRecord] = [:]

    public init() {}

    /// `archive_changed{rev}` 到达时是否需要重新拉取。
    public func needsRefresh(eventRev: Int) -> Bool { rev.map { eventRev > $0 } ?? true }

    /// 合并一份全量快照；返回是否改变了状态（调用方只在 true 时写可观察状态）。
    /// 本机刚收到的动作应答可能比这份快照新：逐条版本更大的保留。
    @discardableResult
    public mutating func accept(_ snapshot: ArchiveSnapshot) -> Bool {
        if let rev, snapshot.rev <= rev { return false }
        var next: [String: ArchiveRemoteRecord] = [:]
        for r in snapshot.records { next[r.targetId] = r }
        for (id, old) in records where old.rev > (next[id]?.rev ?? snapshot.rev) { next[id] = old }
        rev = snapshot.rev
        records = next
        return true
    }

    /// 合并动作应答（200 或 409 附带的当前记录）。不推进全局版本：应答里的版本可能已含他人的写入，
    /// 推进会让随后的 `archive_changed` 被当作旧事件跳过。
    @discardableResult
    public mutating func accept(_ record: ArchiveRemoteRecord) -> Bool {
        if let old = records[record.targetId], old.rev >= record.rev { return false }
        records[record.targetId] = record
        return true
    }

    /// 动作的 baseRev：这条记录自己的版本，缺记录为 0。
    public func baseRev(_ targetId: String) -> Int { records[targetId]?.rev ?? 0 }

    public func record(_ targetId: String) -> ArchiveRemoteRecord? { records[targetId] }
}

public enum ArchiveAction: String, Sendable, Equatable { case archive, restore, delete }

public enum ArchiveFetch: Sendable, Equatable {
    case notModified
    case snapshot(ArchiveSnapshot, etag: String?)
}

/// 设备动作的结果。200（含「状态已经是想要的」的无操作）才算成功；本机的草稿 / 历史副作用只在 `.ok` 之后做（I8）。
public enum ArchiveActionOutcome: Sendable, Equatable {
    case ok(rev: Int, record: ArchiveRemoteRecord)
    /// 409 archive_conflict：别的设备刚改过这条。
    case conflict(current: ArchiveRemoteRecord?)
    /// 409 archive_not_offline：Bridge 不能确认它已离线（在线，或在线状态未知）。
    case notOffline(current: ArchiveRemoteRecord?)
    /// 404 target_not_found。
    case notFound
    /// 403：本设备只读。
    case readOnly

    /// 给用户看的失败原因；成功没有。「暂时无法确认已离线」不说「还在线」：未知状态也会走到这里。
    public var failureText: String? {
        switch self {
        case .ok: nil
        case .conflict: KitL10n.string("另一台设备刚改过这个会话的整理状态")
        case .notOffline: KitL10n.string("暂时无法确认已离线")
        case .notFound: KitL10n.string("找不到这个会话")
        case .readOnly: KitL10n.string("这台设备只能查看，不能整理会话")
        }
    }

    /// 失败时附带的当前记录（调用方合并后刷新位置）。
    public var currentRecord: ArchiveRemoteRecord? {
        switch self {
        case .ok(_, let r): r
        case .conflict(let r), .notOffline(let r): r
        case .notFound, .readOnly: nil
        }
    }
}

/// 一次性迁移：旧的本机记录。
public struct ArchiveImportRecord: Codable, Sendable, Equatable {
    public var targetId: String
    public var absentSince: Int?
    public var archived: ArchiveReason?
    public var deleted: Bool
    public var title: String?
    public var lastActivity: Int?

    public init(targetId: String, absentSince: Int? = nil, archived: ArchiveReason? = nil, deleted: Bool = false, title: String? = nil, lastActivity: Int? = nil) {
        self.targetId = targetId; self.absentSince = absentSince; self.archived = archived; self.deleted = deleted
        self.title = title; self.lastActivity = lastActivity
    }

    /// 取出本机整理记录里属于这台 Bridge 的部分（键为 `bridgeId|targetId`）；没有任何整理信息的记录不导入，按目标编号排序保证批次稳定。
    public static func records(fromLocal local: [String: ArchiveRecord], bridgeId: String?) -> [ArchiveImportRecord] {
        let prefix = ThreadArchiveStore.key(bridgeId: bridgeId, targetId: "")
        return local.compactMap { key, r -> ArchiveImportRecord? in
            guard key.hasPrefix(prefix), r.absentSince != nil || r.archived != nil || r.deleted else { return nil }
            return ArchiveImportRecord(targetId: String(key.dropFirst(prefix.count)), absentSince: r.absentSince, archived: r.archived, deleted: r.deleted, title: r.title, lastActivity: r.lastActivity)
        }.sorted { $0.targetId < $1.targetId }
    }
}

public struct ArchiveImportResult: Codable, Sendable, Equatable {
    public var merged: Int
    public var skipped: Int
    public init(merged: Int, skipped: Int) { self.merged = merged; self.skipped = skipped }
}
