import Foundation

/// #160 Kit-B：Mac 与 iPhone 共用的 GitHub 来源管理文案（中文原文作 key；英文取自 task_160_ui/m3-guide.md §3 的 Mac catalog 译文）。
public enum IssueSourcesCopy {
    /// 确认框的按钮（标题已含「允许读取 <repo>」语义）。
    public static var allow: String { KitL10n.string("允许") }
    public static func addTitle(_ repo: String) -> String { KitL10n.format("允许读取 %@？", repo) }
    public static var addMessage: String { KitL10n.string("这台 Mac 上的 gh 会只读读取这个仓库的 Issue 标题和正文。所有已配对、有读取权限的设备（包括只读设备）都能看到它。随时可以在设置里移除。") }
    public static func removeTitle(_ repo: String) -> String { KitL10n.format("移除 %@？", repo) }
    public static var removeMessage: String { KitL10n.string("移除后不再读取这个仓库；已经派发出去的任务和正文不会被撤回或删除。") }
    public static var remove: String { KitL10n.string("移除") }
    public static var updateFailed: String { KitL10n.string("没能更新来源清单，请稍后重试。") }
    public static var unconfirmed: String { KitL10n.string("没能确认结果，已重新读取清单。") }
    public static var legacyReadOnly: String { KitL10n.string("这台 Bridge 还不支持在 App 里管理来源，请升级 Bridge。下面是启动时导入的列表（只读）。") }
    public static var remoteNoManageMac: String { KitL10n.string("这台 Mac 连接的是远程 Bridge，没有「管理 GitHub 来源」权限，只能查看。") }
    public static var remoteNoManagePhone: String { KitL10n.string("这台设备没有「管理 GitHub 来源」权限，只能查看。可以在 Mac 的配对设备列表里打开。") }
    public static var noGeneration: String { KitL10n.string("这台 Bridge 没有给出来源代次，暂时不能从这里移除。") }
    public static var discovered: String { KitL10n.string("会话目录里发现的仓库") }
    public static var allowEllipsis: String { KitL10n.string("允许读取…") }
    public static var manageToggle: String { KitL10n.string("管理 GitHub 来源") }
    public static var manageToggleHelp: String { KitL10n.string("允许这台设备添加或移除 GitHub 来源仓库。只能给可控、未暂停的设备打开；已暂停的设备可以关闭。") }
    public static func manageToggleFailed(_ name: String, _ reason: String) -> String { KitL10n.format("修改「%@」的来源管理权限失败：%@", name, reason) }
    public static var cannotModifyNow: String { KitL10n.string("这台设备现在不能修改来源清单，请稍后再试。") }
    public static var noManagePermissionSheet: String { KitL10n.string("这台设备没有管理 GitHub 来源的权限，请在设置里处理。") }
}
