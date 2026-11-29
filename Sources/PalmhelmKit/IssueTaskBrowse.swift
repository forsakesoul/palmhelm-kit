import Foundation

// #160 Kit 第一部分：Issue 列表与会话推荐的纯逻辑（读取故障、分页、已加载内筛选、标签、链接定位、推荐分组）与固定文案。
// 不含界面；两端只负责展示。文案 key 为中文原文，英文写在 Localizable.xcstrings。

// MARK: - 读取故障

/// 读取 Issue 或选项时的故障分类。优先按 Bridge 的 reason 判断，没有 reason 时按 code 判断。
public enum IssueTaskReadFault: Equatable, Sendable {
    case legacyBridge
    case ghNotFound, ghUntrusted, ghNotLoggedIn, ghUnknown
    case noSources, repoUnreadable
    case timeout, rateLimited, busy
    case sourceChanged          // 409：从第一页（首屏）重来
    case readOnly, unauthorized, shuttingDown
    case network                // 非 IssueTaskError（传输或解码失败）
    case other(code: String?)

    /// options 200 里的 github.reason；nil 表示可用（返回 nil）。旧码 github_unavailable → .ghUnknown。
    public init?(githubReason: String?) {
        guard let reason = githubReason else { return nil }
        switch reason {
        case "repo_unreadable": self = .repoUnreadable
        case "gh_rate_limited": self = .rateLimited
        case "gh_busy": self = .busy
        case "gh_timeout": self = .timeout
        case "gh_not_logged_in": self = .ghNotLoggedIn
        case "gh_not_found": self = .ghNotFound
        case "gh_untrusted": self = .ghUntrusted
        case "gh_unknown", "github_unavailable": self = .ghUnknown
        case "no_sources": self = .noSources
        default: self = .other(code: reason)
        }
    }

    public static func classify(_ error: Error) -> IssueTaskReadFault {
        guard let e = error as? IssueTaskError else { return .network }
        switch e {
        case .unsupported:
            return .legacyBridge
        case let .http(_, code, reason, _):
            if let reason, let fault = IssueTaskReadFault(githubReason: reason), fault != .other(code: reason) {
                return fault
            }
            switch code {
            case "not_found": return .repoUnreadable
            case "busy": return .busy
            case "source_changed": return .sourceChanged
            case "source_unavailable": return .ghUnknown
            case "read_only": return .readOnly
            case "unauthorized": return .unauthorized
            case "shutting_down": return .shuttingDown
            default: return .other(code: code)
            }
        }
    }
}

public enum IssueTaskSurface: Sendable { case mac, phone }

public enum IssueTaskNoticeAction: Equatable, Sendable { case recheck, retry, reload, allowRepo, upgradeBridge, repair }

public struct IssueTaskNotice: Equatable, Sendable {
    public let title: String
    public let detail: String
    public let action: IssueTaskNoticeAction?
    /// 只在 .mac 上给出（brew install gh / gh auth login）；命令本身不翻译。
    public let command: String?

    public init(title: String, detail: String, action: IssueTaskNoticeAction?, command: String?) {
        self.title = title
        self.detail = detail
        self.action = action
        self.command = command
    }
}

// MARK: - 文案

public enum IssueTaskCopy {
    public static var browseIssues: String { KitL10n.string("浏览 Issue") }
    public static var revealFallback: String { KitL10n.string("已打开原会话，暂未定位到这条任务，记录可能还在同步。") }
    public static var badPage: String { KitL10n.string("Bridge 返回的分页信息不完整，请重试。") }
    private static func t(_ key: String) -> String { KitL10n.string(key) }

    /// 读取故障的标题、说明与动作。`canManageSources` 决定「没有可读取的仓库」能否给出允许读取。
    public static func notice(_ f: IssueTaskReadFault, surface: IssueTaskSurface, canManageSources: Bool) -> IssueTaskNotice {
        let mac = surface == .mac
        switch f {
        case .ghNotFound:
            return IssueTaskNotice(title: t("没找到 GitHub CLI"),
                                   detail: mac ? t("在 Mac 上安装 gh，完成后点「重新检查」。") : t("请在 Mac 上安装 GitHub CLI（gh），完成后点「重新检查」。"),
                                   action: .recheck, command: mac ? "brew install gh" : nil)
        case .ghUntrusted:
            return IssueTaskNotice(title: t("gh 的安装位置不安全"),
                                   detail: mac ? t("Bridge 只使用归你或系统所有、他人不能修改的 gh。请检查 gh 的安装位置和权限，Palmhelm 不会自动修改。") : t("请在 Mac 上检查 gh 的安装位置和权限。"),
                                   action: .recheck, command: nil)
        case .ghNotLoggedIn:
            return IssueTaskNotice(title: t("GitHub CLI 未登录"),
                                   detail: mac ? t("在 Mac 终端运行 gh auth login，完成后点「重新检查」。") : t("请在 Mac 上登录 GitHub CLI，完成后点「重新检查」。"),
                                   action: .recheck, command: mac ? "gh auth login" : nil)
        case .ghUnknown:
            return IssueTaskNotice(title: t("暂时无法确认 GitHub CLI 状态"), detail: t("点「重新检查」再试一次。"), action: .recheck, command: nil)
        case .noSources:
            if canManageSources {
                return IssueTaskNotice(title: t("还没有可读取的仓库"), detail: t("允许读取一个仓库后，就能在这里选 Issue。"), action: .allowRepo, command: nil)
            }
            if !mac {
                return IssueTaskNotice(title: t("还没有可读取的仓库"),
                                       detail: t("这台设备还不能管理 GitHub 来源。请在 Mac「设置 → 设备」里为它打开「管理 GitHub 来源」。"),
                                       action: nil, command: nil)
            }
            return IssueTaskNotice(title: t("还没有可读取的仓库"), detail: t("允许读取一个仓库后，就能在这里选 Issue。"), action: nil, command: nil)
        case .repoUnreadable:
            return IssueTaskNotice(title: t("读不到这个仓库"), detail: t("这台 Mac 上的 gh 账号没有读取权限，或仓库不存在。"), action: nil, command: nil)
        case .timeout:
            return IssueTaskNotice(title: t("读取超时"), detail: t("已加载的内容仍可用，可以重试。"), action: .retry, command: nil)
        case .rateLimited:
            return IssueTaskNotice(title: t("GitHub 请求太频繁"), detail: t("请稍后再试。已加载的内容仍可用。"), action: .retry, command: nil)
        case .busy:
            return IssueTaskNotice(title: t("GitHub 读取繁忙"), detail: t("请稍后再试。已加载的内容仍可用。"), action: .retry, command: nil)
        case .sourceChanged:
            return IssueTaskNotice(title: t("内容已更新"), detail: t("请从头重新加载。"), action: .reload, command: nil)
        case .legacyBridge:
            return IssueTaskNotice(title: IssueTaskRules.upgradeCopy, detail: "", action: .upgradeBridge, command: nil)
        case .readOnly:
            return IssueTaskNotice(title: IssueTaskRules.copy(forCode: "read_only"), detail: "", action: nil, command: nil)
        case .unauthorized:
            return IssueTaskNotice(title: IssueTaskRules.copy(forCode: "unauthorized"), detail: "", action: .repair, command: nil)
        case .shuttingDown:
            return IssueTaskNotice(title: IssueTaskRules.copy(forCode: "shutting_down"), detail: "", action: nil, command: nil)
        case .network:
            return IssueTaskNotice(title: t("没能读取"), detail: t("请检查与 Mac 的连接后重试。已加载的内容仍可用。"), action: .retry, command: nil)
        case let .other(code):
            // bad_page：分页信息无效，给专门文案（K8 的 metadataIsValid 失败路径）。
            if code == "bad_page" { return IssueTaskNotice(title: IssueTaskCopy.badPage, detail: "", action: .retry, command: nil) }
            return IssueTaskNotice(title: t("读取失败"), detail: t("请稍后重试。"), action: .retry, command: nil)
        }
    }

    /// 动作按钮文字；升级与修复没有通用按钮（由界面各自处理），返回 nil。
    public static func actionTitle(_ action: IssueTaskNoticeAction) -> String? {
        switch action {
        case .recheck: return t("重新检查")
        case .retry: return t("重试")
        case .reload: return t("重新加载")
        case .allowRepo: return t("允许读取…")
        case .upgradeBridge, .repair: return nil
        }
    }

    public static var copyCommandTitle: String { t("复制命令") }

    /// 评论占位：未知的占位标记走「不可用」文案。
    public static func commentPlaceholder(_ marker: String) -> String {
        switch marker {
        case "sensitive": return t("（评论含敏感内容，已隐藏）")
        case "too_large": return t("（评论正文过长，已隐藏）")
        default: return t("（评论正文暂不可用）")
        }
    }

    public static func loadedCount(loaded: Int, matched: Int) -> String {
        KitL10n.format("已加载 %lld 条 · 匹配 %lld 条", loaded, matched)
    }

    // 列表
    public static func loadingOpen(repo: String) -> String { KitL10n.format("正在读取 %@ 的开放 Issue…", repo) }
    public static func loadingClosed(repo: String) -> String { KitL10n.format("正在读取 %@ 的已关闭 Issue…", repo) }
    public static var loadingMore: String { t("正在加载更多…") }
    public static func noTitleMatch(_ text: String) -> String { KitL10n.format("已加载的 Issue 里没有包含“%@”的标题。", text) }
    public static var noFilterMatch: String { t("已加载的 Issue 里没有符合筛选条件的。") }
    public static var clearFilters: String { t("清除筛选") }
    public static func pageFailed(page: Int, loaded: Int) -> String { KitL10n.format("第 %lld 页读取失败。已加载的 %lld 条仍可用。", page, loaded) }
    public static func allOpenLoaded(_ count: Int) -> String { KitL10n.format("已加载全部开放 Issue（%lld 条）。", count) }
    public static func allClosedLoaded(_ count: Int) -> String { KitL10n.format("已加载全部已关闭的 Issue（%lld 条）。", count) }
    public static func capped(_ count: Int) -> String { KitL10n.format("已加载 %lld 条（上限）。更早的 Issue 请用 #编号或链接定位。", count) }
    public static func noOpenIssues(repo: String) -> String { KitL10n.format("%@ 当前没有开放的 Issue。", repo) }
    public static func noClosedIssues(repo: String) -> String { KitL10n.format("%@ 没有已关闭的 Issue。", repo) }
    public static var showClosed: String { t("看已关闭") }
    public static var writeManualTask: String { t("写手工需求") }
    public static var filterPlaceholder: String { t("筛选已加载的 Issue，或粘贴链接 / 输入 #编号") }
    public static var assignedToMe: String { t("指派给我") }
    public static var createdByMe: String { t("我创建的") }
    public static var recentlyUpdated: String { t("最近更新") }
    public static var labelsTitle: String { t("标签") }
    public static var openState: String { t("开放") }
    public static var closedState: String { t("已关闭") }
    public static var viewerUnknownNotice: String { t("没能确认这台 Mac 上 gh 登录的账号，暂时不能按「我」筛选。") }
    public static var meDefinition: String { t("「我」= 这台 Mac 上 gh 登录的 GitHub 账号") }
    public static var findByNumber: String { t("按 #编号或链接定位") }
    public static func notAllowed(repo: String) -> String { KitL10n.format("%@ 还没允许读取。", repo) }
    public static var allowOnMac: String { t("请在 Mac 上允许读取这个仓库。") }
    public static var chooseRepoFirst: String { t("请先选择仓库。") }

    // 评论
    public static var commentsEmpty: String { t("还没有评论") }
    public static func commentsAllShown(_ count: Int) -> String { KitL10n.format("已显示全部评论（%lld 条）。", count) }
    public static func commentsPartial(_ count: Int) -> String { KitL10n.format("已显示前 %lld 条评论。其余评论请在 GitHub 上查看。", count) }
    public static var commentsChanged: String { t("评论有更新，请从头重新加载。") }

    // 推荐
    public static var recommendedTitle: String { t("推荐") }
    public static var sameRepoReason: String { t("同一仓库") }
    public static var lastDispatchedReason: String { t("上次派发这个仓库") }
    public static var otherSessionsTitle: String { t("其他会话") }
    public static func unavailableCount(_ count: Int) -> String { KitL10n.format("暂不可用（%lld）", count) }
    public static func pane(_ id: String) -> String { KitL10n.format("窗格 %@", id) }
}

// MARK: - 分页（列表与评论共用一个实现）

/// 分页状态机：同一时间只有一个在途请求；换 key 或 start 会令牌加一，旧结果全部作废。默认最多 5 页（历史分页由调用方放宽）。
public struct IssueTaskPager<Item: Identifiable & Equatable & Sendable>: Equatable, Sendable where Item.ID: Hashable & Sendable {
    public let maxPages: Int
    public enum Phase: Equatable, Sendable { case idle, loading, failed(IssueTaskReadFault), end, capped }
    public struct Request: Equatable, Sendable {
        public let key: String
        public let token: Int
        public let page: Int
        public let cursor: String?
    }

    public private(set) var key: String?
    public private(set) var items: [Item] = []
    public private(set) var phase: Phase = .idle
    public private(set) var pagesLoaded = 0
    private var token = 0
    private var nextCursor: String?
    private var lastRequest: Request?

    public init(maxPages: Int = 5) { self.maxPages = maxPages }

    /// 换仓库、状态、Issue 或授权时调用：清空条目，令牌 +1（在途结果作废），返回第 1 页的请求。
    public mutating func start(key: String) -> Request {
        token += 1
        self.key = key
        items = []
        pagesLoaded = 0
        nextCursor = nil
        let r = Request(key: key, token: token, page: 1, cursor: nil)
        lastRequest = r
        phase = .loading
        return r
    }

    /// 只在 idle 且还有下一页时返回请求；在途期间返回 nil，保证同一时间只有一个请求。
    public mutating func next() -> Request? {
        guard phase == .idle, let key, pagesLoaded < maxPages else { return nil }
        let r = Request(key: key, token: token, page: pagesLoaded + 1, cursor: nextCursor)
        lastRequest = r
        phase = .loading
        return r
    }

    /// 只在 failed 时返回同一页的请求。
    public mutating func retry() -> Request? {
        guard case .failed = phase, let r = lastRequest else { return nil }
        phase = .loading
        return r
    }

    /// 令牌或 key 不一致返回 false 并丢弃。按 id 去重，保留先到的那条。
    /// hasMore 且还没到第 5 页 → idle；hasMore 为真但游标缺失而请求用了游标 → end；第 5 页 → capped；否则 → end。
    @discardableResult
    public mutating func accept(_ page: [Item], hasMore: Bool, nextCursor: String?, for r: Request) -> Bool {
        guard r.token == token, r.key == key, phase == .loading else { return false }
        var seen = Set(items.map(\.id))
        for item in page where !seen.contains(item.id) {
            seen.insert(item.id)
            items.append(item)
        }
        pagesLoaded = r.page
        self.nextCursor = nextCursor
        lastRequest = nil
        if hasMore && pagesLoaded < maxPages {
            phase = .idle
        } else if pagesLoaded >= maxPages {
            phase = .capped
        } else {
            phase = .end
        }
        return true
    }

    /// 令牌不一致返回 false。已加载的条目保留，phase 置为 failed。
    @discardableResult
    public mutating func fail(_ f: IssueTaskReadFault, for r: Request) -> Bool {
        guard r.token == token, r.key == key, phase == .loading else { return false }
        lastRequest = r
        phase = .failed(f)
        return true
    }
}

public typealias IssueTaskCommentPager = IssueTaskPager<IssueTaskComment>

public extension IssueTaskPager where Item == IssueTaskComment {
    /// 评论页：只有 hasMore 为真且给出 nextCursor 才能续读；缺游标即结束，不会从首屏误续。
    @discardableResult
    mutating func accept(_ page: IssueTaskCommentPage, for r: Request) -> Bool {
        let cursor = page.hasMore ? page.nextCursor : nil
        return accept(page.items, hasMore: cursor != nil, nextCursor: cursor, for: r)
    }
}
public typealias IssueTaskListRequest = IssueTaskPager<IssueTaskListItem>.Request

/// 列表：分页之外，还保存最近一页的 viewerKnown（只取自最近一次 accept 的列表页，不借 options 推断）。
public struct IssueTaskIssueList: Equatable, Sendable {
    public private(set) var pager = IssueTaskPager<IssueTaskListItem>()
    public private(set) var viewerKnown = false
    /// 来源是否为 v2 读取（由 options 的 readV2 决定，在 applyOptions 中设置；旧 Bridge 为 false）。
    public var readV2 = false

    public init() {}

    public static func key(sourceId: String, state: IssueTaskIssueState) -> String { "\(sourceId)|\(state.rawValue)" }

    public mutating func start(sourceId: String, state: IssueTaskIssueState) -> IssueTaskListRequest {
        viewerKnown = false
        return pager.start(key: Self.key(sourceId: sourceId, state: state))
    }

    public mutating func next() -> IssueTaskListRequest? { pager.next() }

    public mutating func retry() -> IssueTaskListRequest? { pager.retry() }

    /// v2 的分页元数据完整性：缺 hasMore、hasMore 时缺 nextPage、或 nextPage 不是下一页，都是无效回包。旧桥不校验。
    public func metadataIsValid(_ p: IssueTaskListPage, for r: IssueTaskListRequest) -> Bool {
        guard readV2 else { return true }
        guard let more = p.hasMore else { return false }
        if more { return p.nextPage == r.page + 1 }
        return p.nextPage == nil || p.nextPage == r.page + 1   // 末页允许省略 nextPage
    }

    /// 旧 Bridge 页上没有 hasMore（Q1）：hasMore = 页非空且页码小于 5。
    @discardableResult
    public mutating func accept(_ p: IssueTaskListPage, for r: IssueTaskListRequest) -> Bool {
        let more = p.hasMore ?? (!p.items.isEmpty && r.page < pager.maxPages)
        guard pager.accept(p.items, hasMore: more, nextCursor: nil, for: r) else { return false }
        viewerKnown = p.viewerKnown ?? false
        return true
    }

    @discardableResult
    public mutating func fail(_ f: IssueTaskReadFault, for r: IssueTaskListRequest) -> Bool {
        pager.fail(f, for: r)
    }
}

// MARK: - 已加载内筛选与标签

/// 只作用于已加载的条目，不发请求。
public struct IssueTaskFilter: Equatable, Sendable {
    public var text = ""
    public var assignedToMe = false
    public var createdByMe = false
    public var recentlyUpdated = false      // 按 updatedAt 降序（Q3）
    public var labels: Set<String> = []     // 名称，比较时不区分大小写；多选取交集（Q2）

    public init() {}

    public var isActive: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || assignedToMe || createdByMe || recentlyUpdated || !labels.isEmpty
    }

    /// viewerKnown 不为 true 时忽略「我」相关的两个开关（不返回假的 0 条）。
    public func apply(_ items: [IssueTaskListItem], viewerKnown: Bool) -> [IssueTaskListItem] {
        var out = items
        let needle = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !needle.isEmpty {
            if let locator = IssueTaskLocator.parse(needle) {
                let number: Int
                switch locator {
                case let .number(n): number = n
                case let .link(_, n): number = n
                }
                out = out.filter { $0.number == number }
            } else {
                let q = Self.fold(needle)
                out = out.filter { $0.titlePlaceholder == nil && Self.fold($0.title).localizedStandardContains(q) }
            }
        }
        if !labels.isEmpty {
            let want = Set(labels.map { $0.lowercased() })
            out = out.filter { item in
                want.isSubset(of: Set((item.labels ?? []).map { $0.name.lowercased() }))
            }
        }
        if viewerKnown {
            if assignedToMe { out = out.filter { $0.assignedToViewer == true } }
            if createdByMe { out = out.filter { $0.createdByViewer == true } }
        }
        if recentlyUpdated {
            out = out.enumerated().sorted { a, b in
                if a.element.updatedAt != b.element.updatedAt { return a.element.updatedAt > b.element.updatedAt }
                return a.offset < b.offset
            }.map(\.element)
        }
        return out
    }

    /// 全角转半角，使搜索对全半角不敏感。
    static func fold(_ s: String) -> String {
        s.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? s
    }
}

public struct IssueTaskLabelCount: Equatable, Sendable {
    public let label: IssueTaskLabel
    public let count: Int
}

public enum IssueTaskLabels {
    /// 按小写名称聚合已加载条目的标签，保留第一次出现的名称和颜色；按 count 降序、再按名称升序。
    public static func aggregate(_ items: [IssueTaskListItem]) -> [IssueTaskLabelCount] {
        var first: [String: IssueTaskLabel] = [:]
        var counts: [String: Int] = [:]
        for item in items {
            var seen = Set<String>()
            for label in item.labels ?? [] {
                let key = label.name.lowercased()
                if first[key] == nil { first[key] = label }
                if seen.insert(key).inserted { counts[key, default: 0] += 1 }
            }
        }
        return counts.compactMap { key, count in
            first[key].map { IssueTaskLabelCount(label: $0, count: count) }
        }.sorted { a, b in
            if a.count != b.count { return a.count > b.count }
            return a.label.name.lowercased() < b.label.name.lowercased()
        }
    }
}

// MARK: - 链接与 #编号

public enum IssueTaskLocator: Equatable, Sendable {
    case number(Int)
    case link(repo: String, number: Int)

    /// 接受 `#<1–9 位、无前导 0 的数字>` 与 `https://github.com/<o>/<r>/issues/<n>`（去掉 `#…`、`?…` 与末尾 `/` 后校验）。
    /// 其它输入（含 /pull/ 链接）返回 nil，按普通筛选文字处理。
    public static func parse(_ s: String) -> IssueTaskLocator? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("#") {
            let digits = t.dropFirst()
            guard (1...9).contains(digits.count), digits.first != "0", digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let n = Int(digits) else { return nil }
            return .number(n)
        }
        let prefix = "https://github.com/"
        guard t.hasPrefix(prefix) else { return nil }
        var base = t
        if let i = base.firstIndex(of: "#") { base = String(base[..<i]) }
        if let i = base.firstIndex(of: "?") { base = String(base[..<i]) }
        while base.hasSuffix("/") { base.removeLast() }
        guard IssueTaskRules.validReferenceURL(base) else { return nil }
        let parts = base.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, let n = Int(parts[3]) else { return nil }
        return .link(repo: "\(parts[0])/\(parts[1])", number: n)
    }
}

public enum IssueTaskLocateTarget: Equatable, Sendable {
    case read(sourceId: String, number: Int)        // 走详情读取
    case repoNotAllowed(repo: String, number: Int)  // 提示「允许读取…」或请在 Mac 上处理
    case needsSource(number: Int)                   // #编号但还没选仓库
}

public extension IssueTaskLocator {
    /// 链接里的仓库与 sources 按不区分大小写比对；#编号只在当前仓库内查找。
    func resolve(currentSourceId: String?, sources: [IssueTaskSource]) -> IssueTaskLocateTarget {
        switch self {
        case let .number(n):
            guard let sid = currentSourceId else { return .needsSource(number: n) }
            return .read(sourceId: sid, number: n)
        case let .link(repo, n):
            if let src = sources.first(where: { $0.repo.caseInsensitiveCompare(repo) == .orderedSame }) {
                return .read(sourceId: src.sourceId, number: n)
            }
            return .repoNotAllowed(repo: repo, number: n)
        }
    }
}

// MARK: - 推荐分组与同名区分

public enum IssueTaskRecommendReason: Equatable, Sendable { case sameRepo, lastDispatched, claimHolder }

public struct IssueTaskTargetRow: Equatable, Sendable, Identifiable {
    public let target: IssueTaskTarget
    public var id: String { target.targetId }
    public let title: String            // target.displayTitle
    /// 同名时为「引擎 · 窗格 x」（两项都缺失则 nil）。
    public let detail: String?
    public let reasons: [IssueTaskRecommendReason]
    /// 因 Issue 已被领取而置灰时的原因（K2b）；nil 表示可选。
    public var blockedReason: String? = nil
}

public struct IssueTaskTargetGroups: Equatable, Sendable {
    public let recommended: [IssueTaskTargetRow]
    public let others: [IssueTaskTargetRow]
    public let unavailable: [IssueTaskTargetRow]
}

public enum IssueTaskTargets {
    /// requestedSourceId 必须与 options.recommendFor 相同，推荐才生效；否则 recommended 为空，可用目标全部进 others。
    /// claim 只在详情读取成功且卡片为 `.claimed` 时传入；此时非持有者的可用目标全部置灰（K2b，Q2）。
    public static func group(_ o: IssueTaskOptions, requestedSourceId: String?, claim: IssueTaskClaim? = nil) -> IssueTaskTargetGroups {
        let recommendValid = requestedSourceId != nil && o.recommendFor == requestedSourceId

        var titleCounts: [String: Int] = [:]
        for t in o.targets { titleCounts[t.displayTitle, default: 0] += 1 }

        func detail(_ t: IssueTaskTarget) -> String? {
            guard titleCounts[t.displayTitle, default: 0] > 1 else { return nil }
            let parts = [ThreadIdentity.kindLabel(t.engine), t.pane.map { IssueTaskCopy.pane($0) }]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            return parts.isEmpty ? nil : parts.joined(separator: " · ")
        }

        func row(_ t: IssueTaskTarget) -> IssueTaskTargetRow {
            var reasons: [IssueTaskRecommendReason] = []
            if recommendValid {
                if t.repoMatch == true { reasons.append(.sameRepo) }
                if t.lastDispatchedForRepo != nil { reasons.append(.lastDispatched) }
            }
            return IssueTaskTargetRow(target: t, title: t.displayTitle, detail: detail(t), reasons: reasons)
        }

        let usable = o.targets.filter(\.usable)
        let recommendedTargets = recommendValid
            ? usable.enumerated()
                .filter { $0.element.repoMatch == true || $0.element.lastDispatchedForRepo != nil }
                .sorted { a, b in
                    let ka = sortKey(a.element)
                    let kb = sortKey(b.element)
                    if ka != kb { return ka < kb }
                    return a.offset < b.offset
                }
                .map(\.element)
            : []
        let recommendedIds = Set(recommendedTargets.map(\.targetId))
        let others = usable.filter { !recommendedIds.contains($0.targetId) }
        let unavailable = o.targets.filter { !$0.usable }
        let base = IssueTaskTargetGroups(recommended: recommendedTargets.map(row),
                                         others: others.map(row),
                                         unavailable: unavailable.map(row))
        guard let claim else { return base }
        return applyClaim(claim, to: base, options: o)
    }

    /// 领取态：持有者留在原组（推荐组里加「领取中」理由）；其余可用目标全部置灰并排在原不可用目标之前。
    /// claim 缺 targetId（B3 契约不该出现）时，所有可用目标都置灰。
    private static func applyClaim(_ claim: IssueTaskClaim, to base: IssueTaskTargetGroups, options o: IssueTaskOptions) -> IssueTaskTargetGroups {
        let holder = claim.targetId
        var moved: [IssueTaskTargetRow] = []
        func keep(_ rows: [IssueTaskTargetRow], recommended: Bool) -> [IssueTaskTargetRow] {
            rows.compactMap { r in
                if let holder, r.id == holder {
                    return recommended ? withHolderReason(r) : r
                }
                var blocked = r
                blocked.blockedReason = holder == nil ? IssueTaskClaimCopy.blockedNoHolder : IssueTaskClaimCopy.blockedByOther
                moved.append(blocked)
                return nil
            }
        }
        let recommended = keep(base.recommended, recommended: true)
        let others = keep(base.others, recommended: false)
        return IssueTaskTargetGroups(recommended: recommended, others: others,
                                     unavailable: moved + base.unavailable)
    }

    private static func withHolderReason(_ r: IssueTaskTargetRow) -> IssueTaskTargetRow {
        IssueTaskTargetRow(target: r.target, title: r.title, detail: r.detail,
                           reasons: [.claimHolder] + r.reasons)
    }

    /// 锁定会话（从会话「⋯」进入）时：锁定目标不是持有者，给出阻断原因（派发会被 Bridge 以 issue_claimed 拒绝）。
    public static func lockedTargetBlocked(_ lockedTargetId: String, claim: IssueTaskClaim?, options: IssueTaskOptions?) -> String? {
        guard let claim else { return nil }
        guard let holder = claim.targetId else { return IssueTaskClaimCopy.blockedNoHolder }
        if holder == lockedTargetId { return nil }
        return IssueTaskClaimCopy.lockedBlocked(holder: IssueTaskClaimCopy.holderName(claim: claim, options: options))
    }

    /// 同一仓库优先，其次有派发时刻；时刻新者在前，时刻缺失者最后。
    private static func sortKey(_ t: IssueTaskTarget) -> (Int, Int, Int64) {
        (t.repoMatch == true ? 0 : 1,
         t.lastDispatchedForRepo == nil ? 1 : 0,
         -(t.lastDispatchedForRepo ?? 0))
    }
}

// MARK: - K2b 领取：卡片、动作与文案

/// 详情里的领取卡（A2-plan2b §2.4）。能力位或 claimHistoryKnown 缺失时只能是 `.unsupported`，绝不显示「未领取」。
public enum IssueTaskClaimCard: Equatable, Sendable {
    case unsupported
    case historyUnknown
    case unclaimed
    case claimed(IssueTaskClaim)

    public static func make(options: IssueTaskOptions?, detail: IssueTaskDetail?) -> IssueTaskClaimCard {
        guard IssueTaskRules.claimsSupported(options), let known = detail?.claimHistoryKnown else { return .unsupported }
        if let claim = detail?.claim { return .claimed(claim) }
        return known ? .unclaimed : .historyUnknown
    }
}

/// 领取卡上可用的动作。只有 `.claimed` 才可能有动作；只读设备两项都为假。
public struct IssueTaskClaimActions: Equatable, Sendable {
    public enum Emphasis: Equatable, Sendable { case check, release }
    public let canCheck: Bool
    public let canRelease: Bool
    public let emphasize: Emphasis?

    /// macLocal：Mac 本机（经 Hook 路由）；control/paused：设备权限；canManageSources：options.github.canManageSources。
    public static func make(card: IssueTaskClaimCard, issueClosed: Bool, macLocal: Bool, control: Bool, paused: Bool, canManageSources: Bool) -> IssueTaskClaimActions {
        guard case let .claimed(claim) = card else {
            return IssueTaskClaimActions(canCheck: false, canRelease: false, emphasize: nil)
        }
        let canCheck = macLocal || (control && !paused)
        let canRelease = macLocal || (control && !paused && canManageSources)
        var emphasize: Emphasis?
        if issueClosed && canCheck {
            emphasize = .check
        } else if claim.state == .targetInvalid && canRelease {
            emphasize = .release
        }
        return IssueTaskClaimActions(canCheck: canCheck, canRelease: canRelease, emphasize: emphasize)
    }
}

public enum IssueTaskClaimCopy {
    public static var holderUnverifiable: String { KitL10n.string("领取的会话身份无法核验，请先到详情核对领取。") }
    public static var targetUnavailableReselect: String { KitL10n.string("当前会话不可用，请重新选择。") }
    public static func stateLabel(_ s: IssueTaskClaimState) -> String {
        switch s {
        case .holding: KitL10n.string("持有中")
        case .needsCheck: KitL10n.string("待核对")
        case .targetInvalid: KitL10n.string("会话已失效")
        case .unknown: KitL10n.string("状态未知")
        }
    }

    /// 持有者名称：先用 options 里同 targetId 那一行的显示名（与②一致），再用 holderLabel；都没有时为 nil（显示「另一个会话」）。
    public static func holderName(claim: IssueTaskClaim, options: IssueTaskOptions?) -> String? {
        if let tid = claim.targetId, let t = options?.targets.first(where: { $0.targetId == tid }) { return t.displayTitle }
        if let h = claim.holderLabel, !h.isEmpty { return h }
        return nil
    }

    public static func claimedLine(_ claim: IssueTaskClaim, options: IssueTaskOptions?) -> String {
        guard let name = holderName(claim: claim, options: options) else { return KitL10n.string("由另一个会话领取") }
        return KitL10n.format("由「%@」领取", name)
    }

    public static func checkedLine(_ ms: Int64?) -> String? {
        guard let ms else { return nil }
        return KitL10n.format("上次核对 %@", KitL10n.formatted(Date(timeIntervalSince1970: Double(ms) / 1000), date: .abbreviated, time: .shortened))
    }

    public static func outcome(_ o: IssueTaskClaimOutcome) -> String {
        switch o {
        case let .released(cancelled, mayStillRun):
            var text = cancelled > 0
                ? KitL10n.format("已释放领取，取消了 %lld 条未发出的排队任务。", cancelled)
                : KitL10n.string("已释放领取。")
            if mayStillRun { text += " " + KitL10n.string("有任务已发出或结果不明，旧会话可能仍在处理。") }
            return text
        case .stillHeld:
            return KitL10n.string("已核对，领取仍保留。")
        case let .refused(code):
            return IssueTaskRules.claimCopy(forCode: code ?? "")
        case .unknown:
            return KitL10n.string("没能确认结果，请刷新后查看。")
        }
    }

    public static var blockedNoHolder: String { KitL10n.string("这个 Issue 已被领取") }
    public static var blockedByOther: String { KitL10n.string("这个 Issue 已被其他会话领取。") }
    public static func lockedBlocked(holder: String?) -> String {
        guard let holder else { return KitL10n.string("这个 Issue 已被其他会话领取，只能派给它。") }
        return KitL10n.format("这个 Issue 已被「%@」领取，只能派给它。", holder)
    }
    public static var releaseConfirmTitle: String { KitL10n.string("释放这个 Issue 的领取？") }
    public static var releaseConfirmBody: String {
        KitL10n.string("释放后其他会话可以领取它。已发出或结果不明的任务不会被撤回，旧会话可能仍在处理。")
    }
    public static var closedWithCheck: String { KitL10n.string("GitHub 上已关闭，核对后会释放领取。") }
    public static var closedReadOnly: String { KitL10n.string("GitHub 上已关闭。可以在 Mac 或可控设备上核对领取。") }
    public static var reopenNote: String { KitL10n.string("重新打开后不会自动领取；旧会话可能还在处理之前的任务。") }
    public static var unsupportedBridge: String { KitL10n.string("这台 Bridge 还不支持领取，请升级 Bridge。") }
    public static var unclaimed: String { KitL10n.string("未领取") }
    public static var historyUnknown: String { KitL10n.string("暂无领取记录") }
    public static var claimedHere: String { KitL10n.string("领取中") }
    public static var checkClaim: String { KitL10n.string("核对领取") }
    public static var releaseClaim: String { KitL10n.string("释放领取") }
    public static var closedOnGitHub: String { KitL10n.string("GitHub 上已关闭") }
}

// MARK: - K2b 历史：派发状态与显示规则

/// 历史行的派发状态：复用 OutgoingPhase 的文案；Bridge 给出未知值时显示「状态不可用」（不猜）。
public enum IssueTaskHistoryPhase: Equatable, Sendable {
    case outgoing(OutgoingPhase)
    case unavailable

    public init(_ raw: String) {
        switch raw {
        case "queued": self = .outgoing(.queued)
        case "sending": self = .outgoing(.dispatching)       // 客户端的 .sending 指本机「发送中…」，这里指 Bridge 已认领
        case "delivered": self = .outgoing(.delivered)
        case "done": self = .outgoing(.done)
        case "withdrawn": self = .outgoing(.withdrawn)
        case "expired": self = .outgoing(.expired)
        case "expired_uncertain": self = .outgoing(.queueStopped)
        case "unknown": self = .outgoing(.unknown)
        case "rejected": self = .outgoing(.rejected)
        case "paused": self = .outgoing(.stoppedUncertain)   // 普通暂停无法证明未发出，取保守一档
        default: self = .unavailable
        }
    }
}

public enum IssueTaskHistoryCopy {
    public static func stateLabel(_ item: IssueTaskHistoryItem) -> String {
        switch IssueTaskHistoryPhase(item.dispatchState) {
        case let .outgoing(p): return OutgoingStatus.label(p)
        case .unavailable: return KitL10n.string("状态不可用")
        }
    }

    /// 可见 GitHub 行的标题：仓库依次取 options 的来源、URL 解析，都没有时为通用名；后接 #编号。
    public static func title(_ item: IssueTaskHistoryItem, sources: [IssueTaskSource]) -> String {
        let generic = KitL10n.string("GitHub Issue")
        guard let source = item.source, let number = source.number else { return generic }
        let fromSources = source.sourceId.flatMap { sid in sources.first { $0.sourceId == sid }?.repo }
        let repo = fromSources ?? repoFromURL(source.url) ?? generic
        return "\(repo) #\(number)"
    }

    private static func repoFromURL(_ url: String?) -> String? {
        guard let url, let parsed = IssueTaskLocator.parse(url), case let .link(repo, _) = parsed else { return nil }
        return repo
    }

    /// 会话名：先用 options 里同 id 行的显示名，再用历史行自带的 label；不可用时追加后缀。
    public static func target(_ item: IssueTaskHistoryItem, options: IssueTaskOptions?) -> String? {
        guard let t = item.target else { return nil }
        guard let name = options?.targets.first(where: { $0.targetId == t.id })?.displayTitle ?? t.label else { return nil }
        return t.available ? name : KitL10n.format("%@ · 当前不可用", name)
    }

    public static func intent(_ raw: String?) -> String? {
        raw.flatMap(IssueTaskIntent.init(rawValue:)).map(IssueTaskDispatchCopy.intentName)
    }

    /// 只有确实归因到这一条（claimReleased 为真）时才有此行；字段缺失不推断。
    public static func releasedNote(_ item: IssueTaskHistoryItem) -> String? {
        item.claimReleased == true ? KitL10n.string("→ 领取已释放") : nil
    }

    /// 页级提示：Bridge 标明本页只含手工记录（manualOnly），或未筛选且 gh 账号无法核验。
    public static func manualOnlyNotice(_ page: IssueTaskHistoryPage, options: IssueTaskOptions?, filtered: Bool) -> String? {
        // 服务端的 manualOnly 字段优先；只有旧 Bridge 不给该字段时才由本地的 viewerKnown 推断。
        let manualOnly = page.manualOnly ?? (!filtered && options?.github.viewerKnown == false)
        return manualOnly ? KitL10n.string("没能确认 gh 账号，只显示手工需求的记录。") : nil
    }

    /// 历史的固定文案（H6）：两端共用，避免各自造词。
    public static var historyTitle: String { KitL10n.string("派发历史") }
    public static var sourceHidden: String { KitL10n.string("来源已隐藏") }
    public static var dispatchAgain: String { KitL10n.string("再派") }
    public static var noDispatchesInLast30Days: String { KitL10n.string("最近 30 天没有派发记录。") }
    public static var sessionGone: String { KitL10n.string("会话已不存在，请重新选择。") }
    public static var recordsChanged: String { KitL10n.string("记录已更新，请从头重新加载。") }
    public static var repoNoLongerAllowed: String { KitL10n.string("这个仓库已不在允许清单里。") }
    public static var noRecentDispatches: String { KitL10n.string("这个仓库最近 30 天没有派发记录。") }
    public static var allRepositories: String { KitL10n.string("全部仓库") }
    public static var manualTask: String { KitL10n.string("手工需求") }
    public static var viewTask: String { KitL10n.string("查看任务") }
    public static var deviceWindowNote: String { KitL10n.string("只显示本设备 30 天内的派发。") }
    public static var loadingMoreRecords: String { KitL10n.string("正在加载更多记录…") }

    /// 游标或来源失效时给用户的说明；无需说明（none）时为 nil。
    public static func recoveryNotice(_ r: IssueTaskHistoryRecovery) -> String? {
        switch r {
        case .restartFirstPage: recordsChanged
        case .clearSourceFilter: repoNoLongerAllowed
        case .none: nil
        }
    }
}

public struct IssueTaskRedispatch: Equatable, Sendable {
    public let sourceId: String
    public let number: Int
    public let intent: IssueTaskIntent
    public let targetId: String?
}

public enum IssueTaskHistoryActions {
    /// 「再派」：只用于可见的 GitHub 行；只读设备、暂停或派发关闭时不提供。手工行没有可重发的内容（Q5）。
    public static func canRedispatch(_ item: IssueTaskHistoryItem, control: Bool, paused: Bool, dispatchEnabled: Bool) -> Bool {
        item.kind == .github && control && !paused && dispatchEnabled
    }

    /// 从历史行生成新草稿的起点：只带来源、编号、意图与仍可用的目标；不复用旧 UUID 或预览，之后走完整预览与受理。
    public static func redispatchDraft(_ item: IssueTaskHistoryItem, options: IssueTaskOptions) -> IssueTaskRedispatch? {
        guard item.kind == .github, let source = item.source, let sid = source.sourceId, let number = source.number,
              options.sources.contains(where: { $0.sourceId == sid }) else { return nil }
        let intent = item.intent.flatMap(IssueTaskIntent.init(rawValue:)) ?? .implement
        let targetId = item.target.flatMap { t in
            options.targets.contains { $0.targetId == t.id && $0.usable } ? t.id : nil
        }
        return IssueTaskRedispatch(sourceId: sid, number: number, intent: intent, targetId: targetId)
    }

    /// 「查看任务」：只给有事件键、目标仍可用的可见行；隐藏与未知类型按 hidden 处理，不给入口。
    public static func canOpenTask(_ item: IssueTaskHistoryItem) -> Bool {
        !(item.eventKey ?? "").isEmpty && item.kind != .hidden && item.kind != .unknown && item.target?.available == true
    }
}

/// 评论预算（A2-plan2 §2.4，Q3）：本机只估算 UTF-16 用量作提示，以 Bridge 的 413 为准。估算不含模板与 Issue 正文。
public enum IssueTaskBudget {
    public static func estimate(instructions: String, selected: [IssueTaskComment]) -> Int {
        IssueTaskRules.units(instructions) + selected.reduce(0) { $0 + IssueTaskRules.units($1.body) }
    }

    /// 超过上限的 80% 时提示（严格大于；恰好 80% 不提示）。
    public static func nearLimit(_ units: Int, max: Int) -> Bool {
        units * 5 > max * 4
    }
}

/// 评论附件链接（A1-plan §3 ①，Bridge 的 `uploadRe`）：只认无参数的 GitHub 上传资源。
/// 打开前核验：https、固定 host、规范路径（user-attachments/assets/<uuid>）、无 query、fragment、端口或用户信息。
public enum IssueTaskAttachmentRules {
    private static let pattern = #"^https://github\.com/user-attachments/assets/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#

    public static func openableURL(_ raw: String) -> URL? {
        guard raw.range(of: pattern, options: .regularExpression) != nil else { return nil }
        return URL(string: raw)
    }
}
