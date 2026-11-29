import Foundation
import Testing
@testable import PalmhelmKit

// #160 Kit 第一部分：读取故障、分页、已加载内筛选、标签、链接定位、推荐分组与文案完整性。
@Suite struct IssueTaskBrowseTests {
    static let zh = Locale(identifier: "zh-Hans")
    static let en = Locale(identifier: "en")

    static func listItem(_ n: Int, title: String = "t", updated: String = "2026-11-01T00:00:00Z", labels: String = "[]",
                         assigned: Bool? = nil, created: Bool? = nil, titlePlaceholder: String? = nil) throws -> IssueTaskListItem {
        let json = """
        {"number":\(n),"title":"\(title)","state":"open","updatedAt":"\(updated)","url":"https://github.com/o/r/issues/\(n)",\
        "labels":\(labels)\(assigned.map { ",\"assignedToViewer\":\($0)" } ?? "")\(created.map { ",\"createdByViewer\":\($0)" } ?? "")\
        \(titlePlaceholder.map { ",\"titlePlaceholder\":\"\($0)\"" } ?? "")}
        """
        return try JSONDecoder().decode(IssueTaskListItem.self, from: Data(json.utf8))
    }

    static func listPage(_ numbers: [Int], page: Int, hasMore: Bool? = nil, viewerKnown: Bool? = nil) throws -> IssueTaskListPage {
        let items = try numbers.map { try listItem($0) }.map { "{\"number\":\($0.number),\"title\":\"t\",\"state\":\"open\",\"updatedAt\":\"2026-11-01T00:00:00Z\",\"url\":\"u\"}" }
        let more = hasMore.map { ",\"hasMore\":\($0)" } ?? ""
        let viewer = viewerKnown.map { ",\"viewerKnown\":\($0)" } ?? ""
        let json = "{\"items\":[\(items.joined(separator: ","))],\"page\":\(page)\(more)\(viewer)}"
        return try JSONDecoder().decode(IssueTaskListPage.self, from: Data(json.utf8))
    }

    static func options(_ json: String) throws -> IssueTaskOptions {
        try JSONDecoder().decode(IssueTaskOptions.self, from: Data(json.utf8))
    }

    // MARK: 读取故障

    @Test func classifyReasonsAndCodes() throws {
        let reasonCases: [(String, IssueTaskReadFault)] = [
            ("repo_unreadable", .repoUnreadable), ("gh_rate_limited", .rateLimited), ("gh_busy", .busy),
            ("gh_timeout", .timeout), ("gh_not_logged_in", .ghNotLoggedIn), ("gh_not_found", .ghNotFound),
            ("gh_untrusted", .ghUntrusted), ("gh_unknown", .ghUnknown),
        ]
        for (reason, fault) in reasonCases {
            let e = IssueTaskError.http(status: 503, code: "source_unavailable", reason: reason)
            #expect(IssueTaskReadFault.classify(e) == fault, "\(reason)")
        }
        #expect(IssueTaskReadFault.classify(IssueTaskError.http(status: 404, code: "not_found", reason: "repo_unreadable")) == .repoUnreadable)
        #expect(IssueTaskReadFault.classify(IssueTaskError.http(status: 404, code: "not_found")) == .repoUnreadable)
        #expect(IssueTaskReadFault.classify(IssueTaskError.http(status: 503, code: "busy")) == .busy)
        #expect(IssueTaskReadFault.classify(IssueTaskError.http(status: 409, code: "source_changed")) == .sourceChanged)
        #expect(IssueTaskReadFault.classify(IssueTaskError.http(status: 403, code: "read_only")) == .readOnly)
        #expect(IssueTaskReadFault.classify(IssueTaskError.http(status: 401, code: "unauthorized")) == .unauthorized)
        #expect(IssueTaskReadFault.classify(IssueTaskError.http(status: 503, code: "shutting_down")) == .shuttingDown)
        #expect(IssueTaskReadFault.classify(IssueTaskError.unsupported) == .legacyBridge)
        #expect(IssueTaskReadFault.classify(URLError(.notConnectedToInternet)) == .network)
        #expect(IssueTaskReadFault.classify(IssueTaskError.http(status: 500, code: "weird")) == .other(code: "weird"))
    }

    @Test func githubReasonInit() {
        #expect(IssueTaskReadFault(githubReason: nil) == nil, "nil 表示可用")
        #expect(IssueTaskReadFault(githubReason: "no_sources") == .noSources)
        #expect(IssueTaskReadFault(githubReason: "github_unavailable") == .ghUnknown)
    }

    @Test func noticeTableDrivesActionAndCommand() {
        typealias Row = (fault: IssueTaskReadFault, canManage: Bool, action: IssueTaskNoticeAction?, macCommand: String?)
        let rows: [Row] = [
            (.ghNotFound, true, .recheck, "brew install gh"),
            (.ghUntrusted, true, .recheck, nil),
            (.ghNotLoggedIn, true, .recheck, "gh auth login"),
            (.ghUnknown, true, .recheck, nil),
            (.noSources, true, .allowRepo, nil),
            (.noSources, false, nil, nil),
            (.repoUnreadable, true, nil, nil),
            (.timeout, true, .retry, nil),
            (.rateLimited, true, .retry, nil),
            (.busy, true, .retry, nil),
            (.sourceChanged, true, .reload, nil),
            (.legacyBridge, true, .upgradeBridge, nil),
            (.readOnly, true, nil, nil),
            (.unauthorized, true, .repair, nil),
            (.shuttingDown, true, nil, nil),
            (.network, true, .retry, nil),
            (.other(code: "x"), true, .retry, nil),
        ]
        KitL10n.$locale.withValue(Self.zh) {
            for row in rows {
                let mac = IssueTaskCopy.notice(row.fault, surface: .mac, canManageSources: row.canManage)
                let phone = IssueTaskCopy.notice(row.fault, surface: .phone, canManageSources: row.canManage)
                #expect(mac.action == row.action, "\(row.fault) mac action")
                #expect(phone.action == row.action, "\(row.fault) phone action")
                #expect(mac.command == row.macCommand, "\(row.fault) mac command")
                #expect(phone.command == nil, "\(row.fault) phone must not carry a command")
                #expect(!mac.title.isEmpty, "\(row.fault) title")
            }
        }
    }

    @Test func everyCatalogKeyHasEnglishAndSourceChinese() {
        let keys = [
            // Kit-B（K4）共享文案
            "允许",
            "此版本暂不能发送新版派发。",
            "当前意图已不可用，请重新选择",
            "这份草稿用了新版功能，请重新开始旧格式草稿",
            "重新开始",
            "请先重新读取已选评论，或重选评论。",
            "（仅含已加载评论）",
            "评论未加载，估算不完整",
            "所选会话或来源已变化，请重新预览。",
            "来源已变化，请重新选择 Issue。",
            "领取的会话身份无法核验，请先到详情核对领取。",
            "当前会话不可用，请重新选择。",
            "浏览 Issue",
            "已打开原会话，暂未定位到这条任务，记录可能还在同步。",
            "Bridge 返回的分页信息不完整，请重试。",
            "允许读取 %@？",
            "这台 Mac 上的 gh 会只读读取这个仓库的 Issue 标题和正文。所有已配对、有读取权限的设备（包括只读设备）都能看到它。随时可以在设置里移除。",
            "移除 %@？",
            "移除后不再读取这个仓库；已经派发出去的任务和正文不会被撤回或删除。",
            "移除",
            "没能更新来源清单，请稍后重试。",
            "没能确认结果，已重新读取清单。",
            "这台 Bridge 还不支持在 App 里管理来源，请升级 Bridge。下面是启动时导入的列表（只读）。",
            "这台 Mac 连接的是远程 Bridge，没有「管理 GitHub 来源」权限，只能查看。",
            "这台设备没有「管理 GitHub 来源」权限，只能查看。可以在 Mac 的配对设备列表里打开。",
            "这台 Bridge 没有给出来源代次，暂时不能从这里移除。",
            "会话目录里发现的仓库",
            "管理 GitHub 来源",
            "允许这台设备添加或移除 GitHub 来源仓库。只能给可控、未暂停的设备打开；已暂停的设备可以关闭。",
            "修改「%@」的来源管理权限失败：%@",
            "这台设备现在不能修改来源清单，请稍后再试。",
            "这台设备没有管理 GitHub 来源的权限，请在设置里处理。",
            "没找到 GitHub CLI",
            "在 Mac 上安装 gh，完成后点「重新检查」。",
            "请在 Mac 上安装 GitHub CLI（gh），完成后点「重新检查」。",
            "gh 的安装位置不安全",
            "Bridge 只使用归你或系统所有、他人不能修改的 gh。请检查 gh 的安装位置和权限，Palmhelm 不会自动修改。",
            "请在 Mac 上检查 gh 的安装位置和权限。",
            "GitHub CLI 未登录",
            "在 Mac 终端运行 gh auth login，完成后点「重新检查」。",
            "请在 Mac 上登录 GitHub CLI，完成后点「重新检查」。",
            "暂时无法确认 GitHub CLI 状态",
            "点「重新检查」再试一次。",
            "还没有可读取的仓库",
            "允许读取一个仓库后，就能在这里选 Issue。",
            "这台设备还不能管理 GitHub 来源。请在 Mac「设置 → 设备」里为它打开「管理 GitHub 来源」。",
            "读不到这个仓库",
            "这台 Mac 上的 gh 账号没有读取权限，或仓库不存在。",
            "读取超时",
            "已加载的内容仍可用，可以重试。",
            "GitHub 请求太频繁",
            "请稍后再试。已加载的内容仍可用。",
            "GitHub 读取繁忙",
            "内容已更新",
            "请从头重新加载。",
            "派发历史",
            "来源已隐藏",
            "再派",
            "最近 30 天没有派发记录。",
            "会话已不存在，请重新选择。",
            "没能读取",
            "请检查与 Mac 的连接后重试。已加载的内容仍可用。",
            "读取失败",
            "请稍后重试。",
            "重新检查",
            "重试",
            "重新加载",
            "允许读取…",
            "复制命令",
            "正在读取 %@ 的开放 Issue…",
            "正在读取 %@ 的已关闭 Issue…",
            "正在加载更多…",
            "已加载 %lld 条 · 匹配 %lld 条",
            "已加载的 Issue 里没有包含“%@”的标题。",
            "已加载的 Issue 里没有符合筛选条件的。",
            "清除筛选",
            "第 %lld 页读取失败。已加载的 %lld 条仍可用。",
            "已加载全部开放 Issue（%lld 条）。",
            "已加载全部已关闭的 Issue（%lld 条）。",
            "已加载 %lld 条（上限）。更早的 Issue 请用 #编号或链接定位。",
            "%@ 当前没有开放的 Issue。",
            "%@ 没有已关闭的 Issue。",
            "看已关闭",
            "写手工需求",
            "筛选已加载的 Issue，或粘贴链接 / 输入 #编号",
            "指派给我",
            "我创建的",
            "最近更新",
            "标签",
            "开放",
            "已关闭",
            "没能确认这台 Mac 上 gh 登录的账号，暂时不能按「我」筛选。",
            "「我」= 这台 Mac 上 gh 登录的 GitHub 账号",
            "按 #编号或链接定位",
            "%@ 还没允许读取。",
            "请在 Mac 上允许读取这个仓库。",
            "请先选择仓库。",
            "（评论含敏感内容，已隐藏）",
            "（评论正文暂不可用）",
            "（评论正文过长，已隐藏）",
            "还没有评论",
            "已显示全部评论（%lld 条）。",
            "已显示前 %lld 条评论。其余评论请在 GitHub 上查看。",
            "评论有更新，请从头重新加载。",
            "推荐",
            "同一仓库",
            "上次派发这个仓库",
            "其他会话",
            "暂不可用（%lld）",
            "窗格 %@",
            "这台设备还不能管理 GitHub 来源。",
            "来源清单已变化，请刷新后重试。",
            "Issue、评论、模板或会话已变化，这条请求没有派发。请重新预览后再确认。",
            "这条请求已经受理过，回执已过期（超过 30 天）。",
            "这个 Issue 已被其他会话领取。",
            "这个 Issue 已被「%@」领取。",
            "领取状态已变化，请刷新后再试。",
            "正在核对这个领取，请稍后再试。",
            "找不到这个领取，可能已经释放。",
            "加上选中的评论后超过 8000 字符上限。请取消勾选部分评论或精简补充；不会自动截断。",
            "意图",
            "实现",
            "分析",
            "评审",
            "按 Issue 实现并验证",
            "只分析，不修改代码",
            "只评审，不修改代码",
            "意图只写进任务要求，不限制会话的权限。",
            "应用建议",
            "完成后说明改动范围和验证结果。",
            "说明结论的依据，列出还需要确认的问题。",
            "按严重程度列出问题，并给出修改建议。",
            "这台 Bridge 还不支持意图、评论和领取，请升级 Bridge。",
            "预览已过期",
            "重新生成预览",
            "补充已修改，下面的正文是旧的。",
            "选中的评论已变化，下面的正文是旧的。",
            "意图已变化，下面的正文是旧的。",
            "执行会话已变化，下面的正文是旧的。",
            "Issue 已变化，下面的正文是旧的。",
            "模板语言已变化，下面的正文是旧的。",
            "内容已变化，下面的正文是旧的。",
            "加入任务正文",
            "已选 %lld 条评论加入正文",
            "最多选 10 条评论。",
            "这条评论不能加入正文。",
            "补充与评论约 %lld / 8000 字符",
            "有一条结果不明的派发",
            "按原请求重新提交",
            "重新提交会使用原请求和原编号；如果之前已受理，只会返回原来的结果。",
            "无法确认上次派发是否已受理，请到会话里查看。",
            "Bridge 已拒绝这条请求。",
            "这条请求没有受理，内容已变化。请重新预览后再派发。",
            "放弃这条提交",
            "如果之前的请求仍在处理，放弃后再派发可能会重复。",
            "选中的评论有更新，已移除 %lld 条，请重新勾选。",
            // K2b 领取与历史（A2-plan2b §4、H6）
            "持有中", "待核对", "会话已失效", "状态未知", "由「%@」领取", "由另一个会话领取", "上次核对 %@",
            "已释放领取，取消了 %lld 条未发出的排队任务。", "已释放领取。", "有任务已发出或结果不明，旧会话可能仍在处理。",
            "已核对，领取仍保留。", "没能确认结果，请刷新后查看。", "记录已更新，请从头重新加载。", "这个仓库已不在允许清单里。", "这个仓库最近 30 天没有派发记录。", "全部仓库", "手工需求", "查看任务", "只显示本设备 30 天内的派发。", "正在加载更多记录…", "领取失败，请刷新后再试。", "这个 Issue 已被领取", "这个 Issue 已被其他会话领取。",
            "这个 Issue 已被其他会话领取，只能派给它。", "这个 Issue 已被「%@」领取，只能派给它。", "释放这个 Issue 的领取？",
            "释放后其他会话可以领取它。已发出或结果不明的任务不会被撤回，旧会话可能仍在处理。", "GitHub 上已关闭，核对后会释放领取。",
            "GitHub 上已关闭。可以在 Mac 或可控设备上核对领取。", "重新打开后不会自动领取；旧会话可能还在处理之前的任务。",
            "这台 Bridge 还不支持领取，请升级 Bridge。", "未领取", "暂无领取记录", "领取中", "核对领取", "释放领取", "GitHub 上已关闭",
            "状态不可用", "%@ · 当前不可用", "→ 领取已释放", "没能确认 gh 账号，只显示手工需求的记录。",
            "找不到这个领取，可能已经释放。", "领取状态已变化，请刷新后再试。", "正在核对这个领取，请稍后再试。", "来源或账号已变化，请刷新后再核对。"
        ]
        for key in keys {
            let en = KitL10n.$locale.withValue(Self.en) { KitL10n.string(key) }
            let zh = KitL10n.$locale.withValue(Self.zh) { KitL10n.string(key) }
            #expect(en != key, "en missing: \(key)")
            #expect(zh == key, "zh-Hans must equal source: \(key)")
        }
    }

    // MARK: 分页

    @Test func pagerBasicFlowAndInFlight() throws {
        var p = IssueTaskPager<IssueTaskListItem>()
        let r1 = p.start(key: "k")
        let inFlight = p.next(); #expect(inFlight == nil, "在途期间不发第二个请求")
        p.accept([try Self.listItem(1), try Self.listItem(2)], hasMore: true, nextCursor: nil, for: r1)
        let req94 = p.next(); let r2 = try #require(req94)
        #expect(r2.page == 2)
        let afterFull = p.next(); #expect(afterFull == nil)
    }

    @Test func pagerStaleResultsDropped() throws {
        var p = IssueTaskPager<IssueTaskListItem>()
        let old = p.start(key: "a")
        let fresh = p.start(key: "b")
        let staleAccepted = p.accept([try Self.listItem(1)], hasMore: false, nextCursor: nil, for: old); #expect(!staleAccepted)
        let staleFailed = p.fail(.network, for: old); #expect(!staleFailed)
        #expect(p.items.isEmpty)
        #expect(p.key == "b" && fresh.key == "b")
    }

    @Test func pagerKeepsItemsOnFailureAndRetriesSamePage() throws {
        var p = IssueTaskPager<IssueTaskListItem>()
        let r1 = p.start(key: "k")
        p.accept([try Self.listItem(1)], hasMore: true, nextCursor: nil, for: r1)
        let req113 = p.next(); let r2 = try #require(req113)
        p.accept([try Self.listItem(2)], hasMore: true, nextCursor: nil, for: r2)
        let req115 = p.next(); let r3 = try #require(req115)
        let failedNow = p.fail(.network, for: r3); #expect(failedNow)
        #expect(p.items.count == 2)
        #expect(p.phase == .failed(.network))
        let req119 = p.retry(); let again = try #require(req119)
        #expect(again.page == 3)
        let afterFull = p.next(); #expect(afterFull == nil)
    }

    @Test func pagerDeduplicatesKeepingFirst() throws {
        var p = IssueTaskPager<IssueTaskListItem>()
        let r1 = p.start(key: "k")
        p.accept([try Self.listItem(1, title: "first"), try Self.listItem(2)], hasMore: true, nextCursor: nil, for: r1)
        let req128 = p.next(); let r2 = try #require(req128)
        p.accept([try Self.listItem(2, title: "second"), try Self.listItem(3)], hasMore: true, nextCursor: nil, for: r2)
        #expect(p.items.map(\.number) == [1, 2, 3])
        #expect(p.items[1].title == "t", "保留先到的那条")
    }

    @Test func pagerBoundaries() throws {
        var p = IssueTaskPager<IssueTaskListItem>()
        let r1 = p.start(key: "k")
        p.accept([], hasMore: true, nextCursor: nil, for: r1)
        #expect(p.phase == .idle, "空页（如全是 PR）后仍按 hasMore 继续")
        let nxt = p.next(); #expect(nxt != nil)
        var q = IssueTaskPager<IssueTaskListItem>()
        var r = q.start(key: "k")
        for page in 1...5 {
            q.accept([], hasMore: page < 5, nextCursor: nil, for: r)
            if page < 5 { let nq = q.next(); r = try #require(nq) }
        }
        #expect(q.phase == .capped)
    }

    @Test func commentCursorWithoutTokenEnds() throws {
        var p = IssueTaskPager<IssueTaskComment>()
        let r1 = p.start(key: "k")
        p.accept(IssueTaskCommentPage(items: [], hasMore: true, nextCursor: "c1"), for: r1)
        let nq = p.next()
        let r2 = try #require(nq)
        #expect(r2.cursor == "c1")
        p.accept(IssueTaskCommentPage(items: [], hasMore: true, nextCursor: nil), for: r2)
        #expect(p.phase == .end, "hasMore 但缺游标：结束，不从首屏误续")
    }

    @Test func legacyBridgePagingInference() throws {
        var list = IssueTaskIssueList()
        let r1 = list.start(sourceId: "0123456789abcdef", state: .open)
        list.accept(try Self.listPage([1], page: 1), for: r1)
        #expect(list.pager.phase == .idle, "旧 Bridge：非空页继续")
        var empty = IssueTaskIssueList()
        let e1 = empty.start(sourceId: "0123456789abcdef", state: .open)
        empty.accept(try Self.listPage([], page: 1), for: e1)
        #expect(empty.pager.phase == .end, "旧 Bridge：空页结束")
        var capped = IssueTaskIssueList()
        var r = capped.start(sourceId: "0123456789abcdef", state: .open)
        for page in 1...5 {
            capped.accept(try Self.listPage([page], page: page), for: r)
            if page < 5 { let nc = capped.next(); r = try #require(nc) }
        }
        #expect(capped.pager.phase == .capped)
    }

    @Test func viewerKnownComesFromListPage() throws {
        var list = IssueTaskIssueList()
        let r = list.start(sourceId: "0123456789abcdef", state: .open)
        list.accept(try Self.listPage([1], page: 1, hasMore: false, viewerKnown: true), for: r)
        #expect(list.viewerKnown)
        _ = list.start(sourceId: "0123456789abcdef", state: .closed)
        #expect(!list.viewerKnown, "换状态后不沿用上一页的身份结论")
    }

    // MARK: 筛选、标签与定位

    @Test func textMatchFoldsWidthAndSkipsPlaceholders() throws {
        let items = [
            try Self.listItem(1, title: "ＡＢＣ bug"),
            try Self.listItem(2, title: "secret", titlePlaceholder: "sensitive"),
            try Self.listItem(12, title: "other"),
        ]
        var f = IssueTaskFilter()
        f.text = "abc"
        #expect(f.apply(items, viewerKnown: false).map(\.number) == [1], "全半角与大小写不敏感")
        f.text = "secret"
        #expect(f.apply(items, viewerKnown: false).isEmpty, "占位标题不参与匹配")
        f.text = "#12"
        #expect(f.apply(items, viewerKnown: false).map(\.number) == [12])
        f.text = "https://github.com/o/r/issues/1?x"
        #expect(f.apply(items, viewerKnown: false).map(\.number) == [1])
    }

    @Test func meFiltersIgnoredWhenViewerUnknown() throws {
        let items = [try Self.listItem(1, assigned: true), try Self.listItem(2, assigned: false)]
        var f = IssueTaskFilter()
        f.assignedToMe = true
        #expect(f.apply(items, viewerKnown: false).map(\.number) == [1, 2])
        #expect(f.apply(items, viewerKnown: true).map(\.number) == [1])
    }

    @Test func labelsIntersectAndAggregate() throws {
        let items = [
            try Self.listItem(1, labels: #"[{"name":"Bug","color":"ff0000"},{"name":"UI","color":"00ff00"}]"#),
            try Self.listItem(2, labels: #"[{"name":"bug","color":"aaaaaa"}]"#),
        ]
        var f = IssueTaskFilter()
        f.labels = ["bug", "ui"]
        #expect(f.apply(items, viewerKnown: false).map(\.number) == [1], "多选取交集，大小写不敏感")
        let counts = IssueTaskLabels.aggregate(items)
        #expect(counts.map(\.count) == [2, 1])
        #expect(counts[0].label.name == "Bug" && counts[0].label.color == "ff0000", "保留首次出现的名称和颜色")
    }

    @Test func recentlyUpdatedIsStable() throws {
        let items = [
            try Self.listItem(1, updated: "2026-11-01T00:00:00Z"),
            try Self.listItem(2, updated: "2026-11-03T00:00:00Z"),
            try Self.listItem(3, updated: "2026-11-01T00:00:00Z"),
        ]
        var f = IssueTaskFilter()
        f.recentlyUpdated = true
        #expect(f.apply(items, viewerKnown: false).map(\.number) == [2, 1, 3])
    }

    @Test func locatorParsing() {
        #expect(IssueTaskLocator.parse("#7") == .number(7))
        #expect(IssueTaskLocator.parse("https://github.com/o/r/issues/7") == .link(repo: "o/r", number: 7))
        #expect(IssueTaskLocator.parse("https://github.com/o/r/issues/7#issuecomment-1") == .link(repo: "o/r", number: 7))
        #expect(IssueTaskLocator.parse("https://github.com/o/r/issues/7?x") == .link(repo: "o/r", number: 7))
        #expect(IssueTaskLocator.parse("https://github.com/o/r/issues/7/") == .link(repo: "o/r", number: 7))
        for bad in ["#0", "#012", "7", "https://github.com/o/r/pull/7", "http://github.com/o/r/issues/7",
                    "#1234567890", "https://gitlab.com/o/r/issues/7"] {
            #expect(IssueTaskLocator.parse(bad) == nil, "\(bad)")
        }
    }

    @Test func locatorResolve() {
        let sources = [IssueTaskSource(sourceId: "0123456789abcdef", repo: "Octo/Handoff")]
        #expect(IssueTaskLocator.link(repo: "octo/handoff", number: 3).resolve(currentSourceId: nil, sources: sources)
                == .read(sourceId: "0123456789abcdef", number: 3))
        #expect(IssueTaskLocator.link(repo: "o/x", number: 3).resolve(currentSourceId: nil, sources: sources)
                == .repoNotAllowed(repo: "o/x", number: 3))
        #expect(IssueTaskLocator.number(3).resolve(currentSourceId: nil, sources: sources) == .needsSource(number: 3))
    }

    // MARK: 推荐分组

    static let grouped = """
    {"createSupported":true,"dispatchEnabled":true,
     "github":{"available":true,"createSupported":true},
     "sources":[{"sourceId":"0123456789abcdef","repo":"octo/handoff"}],
     "recommendFor":"0123456789abcdef",
     "targets":[
       {"targetId":"a","label":"x","destinationVersion":"v","reason":null,"displayName":"A","repoMatch":true,"lastDispatchedForRepo":1770000000000},
       {"targetId":"b","label":"y","destinationVersion":"v","reason":null,"displayName":"B","repoMatch":true,"lastDispatchedForRepo":null},
       {"targetId":"c","label":"z","destinationVersion":"v","reason":null,"displayName":"C","repoMatch":false,"lastDispatchedForRepo":1770000000001},
       {"targetId":"d","label":"w","destinationVersion":null,"reason":"target_unavailable","displayName":"D","repoMatch":true,"lastDispatchedForRepo":null},
       {"targetId":"e","label":"v","destinationVersion":"v","reason":null,"displayName":"E","repoMatch":false,"lastDispatchedForRepo":null}
     ],
     "maxPromptUnits":8000}
    """

    @Test func groupingOrderAndUnavailable() throws {
        let o = try Self.options(Self.grouped)
        let g = IssueTaskTargets.group(o, requestedSourceId: "0123456789abcdef")
        #expect(g.recommended.map(\.id) == ["a", "b", "c"], "repoMatch 与时刻都有的排最前")
        #expect(g.others.map(\.id) == ["e"])
        #expect(g.unavailable.map(\.id) == ["d"], "不可用即使 repoMatch 为真也只进 unavailable")
        #expect(g.recommended[0].reasons == [.sameRepo, .lastDispatched])
    }

    @Test func noRecommendationWhenSourceDiffers() throws {
        let o = try Self.options(Self.grouped)
        let g = IssueTaskTargets.group(o, requestedSourceId: "ffffffffffffffff")
        #expect(g.recommended.isEmpty)
        #expect(g.others.map(\.id) == ["a", "b", "c", "e"])
        let none = IssueTaskTargets.group(o, requestedSourceId: nil)
        #expect(none.recommended.isEmpty)
    }

    @Test func sameNameDetail() throws {
        try KitL10n.$locale.withValue(Self.zh) {
            let json = """
            {"createSupported":true,"dispatchEnabled":true,"github":{"available":true,"createSupported":true},"sources":[],
             "targets":[
               {"targetId":"p","label":"app · design","destinationVersion":"v","reason":null,"displayName":"app · design","engine":"claude","pane":"w6G:p5"},
               {"targetId":"q","label":"app · design","destinationVersion":"v","reason":null,"displayName":"app · design","engine":"claude","pane":"w6G:p5"},
               {"targetId":"r","label":"app · other","destinationVersion":"v","reason":null,"displayName":"app · other"}
             ],"maxPromptUnits":8000}
            """
            let g = IssueTaskTargets.group(try Self.options(json), requestedSourceId: nil)
            #expect(g.others.map(\.detail) == ["Claude · 窗格 w6G:p5", "Claude · 窗格 w6G:p5", nil])
        }
    }

    // MARK: 传输兼容

    struct OldTransport: IssueTaskTransport {
        func issueTaskOptions() async throws -> IssueTaskOptions { throw IssueTaskError.unsupported }
        func issueTaskList(sourceId: String, page: Int) async throws -> IssueTaskListPage { throw IssueTaskError.unsupported }
        func issueTaskDetail(sourceId: String, number: Int) async throws -> IssueTaskDetail { throw IssueTaskError.unsupported }
        func issueTaskPreview(_ request: IssueTaskRequest) async throws -> IssueTaskPreview { throw IssueTaskError.unsupported }
        func issueTaskCreate(_ request: IssueTaskRequest) async throws -> IssueTaskCreated { throw IssueTaskError.unsupported }
    }

    @Test func oldTransportDefaultsAreSourceCompatible() async throws {
        let t = OldTransport()
        await #expect(throws: IssueTaskError.unsupported) {
            _ = try await t.issueTaskOptions(IssueTaskOptionsQuery(sourceId: "x"))
        }
        await #expect(throws: IssueTaskError.unsupported) {
            _ = try await t.issueTaskList(sourceId: "x", state: .closed, page: 1)
        }
        await #expect(throws: IssueTaskError.unsupported) {
            _ = try await t.issueTaskComments(sourceId: "x", number: 1, cursor: nil)
        }
        await #expect(throws: IssueTaskError.unsupported) {
            _ = try await t.addSource(repo: "octo/handoff")
        }
        await #expect(throws: IssueTaskError.unsupported) {
            _ = try await t.removeSource(sourceId: "0123456789abcdef", generation: "1")
        }
    }

    @Test func badSourceIdRejectedBeforeRequest() async throws {
        let client = BridgeClient(endpoint: BridgeEndpoint(host: "127.0.0.1", port: 9), token: nil)
        await #expect(throws: BridgeError.badURL) {
            _ = try await client.issueTaskRemoveSource(sourceId: "../x", generation: "1")
        }
    }
}
