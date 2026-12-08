import Testing
import Foundation
@testable import PalmhelmKit

// #261 S2：目录分组的纯规则与新字段的解码（旧 Bridge 缺字段、未知 source 都降级为平铺的「正在使用」）。
struct LaunchDirGroupingTests {
    private func dir(_ p: String, _ source: LaunchDirSource? = nil, open: Bool? = nil, missing: Bool? = nil) -> LaunchDir {
        LaunchDir(path: p, workspace: "w", source: source, open: open, missing: missing)
    }

    @Test func decodesNewFieldsAndToleratesOldAndUnknown() throws {
        let json = #"{"agents":[],"dirs":[{"path":"/a","workspace":"w","source":"active","open":true},{"path":"/b","workspace":"w","source":"favorite","open":false,"missing":true},{"path":"/c","workspace":"w"},{"path":"/d","workspace":"w","source":"future"}]}"#
        let dirs = try JSONDecoder().decode(LaunchOptions.self, from: Data(json.utf8)).dirs
        #expect(dirs[0] == dir("/a", .active, open: true))
        #expect(dirs[1] == dir("/b", .favorite, open: false, missing: true))
        #expect(dirs[2].source == nil && dirs[2].open == nil && dirs[2].missing == nil)
        #expect(dirs[3].source == nil, "an unknown source decodes as absent instead of failing the list")
    }

    @Test func oldBridgeIsOneFlatActiveGroup() {
        let s = LaunchDirGrouping.sections([dir("/a"), dir("/b")], lastUsed: nil)
        #expect(s.map(\.kind) == [.active])
        #expect(s[0].items.map(\.dir.path) == ["/a", "/b"])
        #expect(s[0].items.allSatisfy { $0.badge == nil && $0.selectable })
    }

    @Test func splitsIntoTwoGroupsInOrderAndOmitsEmptyOnes() {
        let dirs = [dir("/f1", .favorite, open: false), dir("/a1", .active, open: true), dir("/f2", .favorite, open: false), dir("/a2", .active, open: true)]
        let s = LaunchDirGrouping.sections(dirs, lastUsed: nil)
        #expect(s.map(\.kind) == [.active, .favorite])
        #expect(s[0].items.map(\.dir.path) == ["/a1", "/a2"])
        #expect(s[1].items.map(\.dir.path) == ["/f1", "/f2"])
        #expect(LaunchDirGrouping.sections([dir("/f1", .favorite, open: false)], lastUsed: nil).map(\.kind) == [.favorite])
        #expect(LaunchDirGrouping.sections([], lastUsed: nil).isEmpty)
    }

    @Test func lastUsedGoesFirstInItsOwnGroup() {
        let dirs = [dir("/a1", .active, open: true), dir("/a2", .active, open: true), dir("/f1", .favorite, open: false), dir("/f2", .favorite, open: false)]
        let a = LaunchDirGrouping.sections(dirs, lastUsed: "/a2")
        #expect(a[0].items.map(\.dir.path) == ["/a2", "/a1"])
        #expect(a[1].items.map(\.dir.path) == ["/f1", "/f2"])
        let f = LaunchDirGrouping.sections(dirs, lastUsed: "/f2")
        #expect(f[0].items.map(\.dir.path) == ["/a1", "/a2"])
        #expect(f[1].items.map(\.dir.path) == ["/f2", "/f1"])
        #expect(LaunchDirGrouping.sections(dirs, lastUsed: "/gone")[0].items.map(\.dir.path) == ["/a1", "/a2"], "a last-used path that is not listed changes nothing")
    }

    @Test func badgesFollowOpenAndMissing() {
        let s = LaunchDirGrouping.sections([dir("/a", .active, open: true), dir("/f1", .favorite, open: false), dir("/f2", .favorite, open: false, missing: true), dir("/f3", .favorite, open: true)], lastUsed: nil)
        #expect(s[0].items[0].badge == nil)
        #expect(s[1].items.map(\.badge) == [.notOpen, .missing, nil])
        #expect(s[1].items.map(\.selectable) == [true, false, true], "a missing folder cannot be chosen")
        #expect(LaunchDirGrouping.Badge.notOpen.text == KitL10n.string("未打开 · 将新建工作区"))
        #expect(LaunchDirGrouping.Badge.missing.text == LaunchDirGrouping.missingText)
    }

    @Test func titlesAndEmptyTextAreLocalized() {
        let s = LaunchDirGrouping.sections([dir("/a", .active), dir("/f", .favorite, open: false)], lastUsed: nil)
        #expect(s.map(\.title) == [KitL10n.string("正在使用"), KitL10n.string("常用目录")])
        #expect(!LaunchDirGrouping.emptyText.isEmpty)
    }
}
