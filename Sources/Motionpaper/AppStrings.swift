import Foundation

enum AppStrings {
    static func string(_ key: String, zhHans: String, en: String) -> String {
        let sentinel = "\u{0000}\(key)\u{0000}"
        let resolved = Bundle.main.localizedString(forKey: key, value: sentinel, table: nil)
        if resolved != sentinel { return resolved }
        let prefersChinese = Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false
        return prefersChinese ? zhHans : en
    }

    static var appSummary: String {
        string("app.summary", zhHans: "解锁后，让动态墙纸继续播放。", en: "Keep your wallpaper playing after you unlock your Mac.")
    }

    static var runInBackground: String {
        string("app.background", zhHans: "转入后台运行", en: "Run in Background")
    }

    static var backgroundHint: String {
        string("app.backgroundHint", zhHans: "关闭窗口后，Motionpaper 会在后台运行。可从「应用程序」或聚焦搜索重新打开。", en: "Motionpaper keeps running when you close this window. Reopen it from Applications or Spotlight.")
    }

    static var wallpaper: String {
        string("app.wallpaper", zhHans: "动态墙纸", en: "Dynamic Wallpaper")
    }

    static var wallpaperHint: String {
        string("app.wallpaperHint", zhHans: "选择并下载 macOS 航拍或视频墙纸。", en: "Choose and download a macOS aerial or video wallpaper.")
    }

    static var wallpaperSettings: String {
        string("app.wallpaperSettings", zhHans: "墙纸设置…", en: "Wallpaper Settings…")
    }

    static var support: String {
        string("app.support", zhHans: "诊断与支持", en: "Diagnostics & Support")
    }

    static var playbackEnabled: String {
        string("playback.status.enabled", zhHans: "播放中", en: "Playing")
    }

    static func commitTooltip(_ shortCommit: String) -> String {
        String(format: string("app.version.commitTooltip", zhHans: "当前提交：%@", en: "Current commit: %@"), shortCommit)
    }

    static var playbackStopped: String {
        string("playback.status.stopped", zhHans: "播放已停止", en: "Playback Stopped")
    }

    static var playbackLowPowerPaused: String {
        string("playback.status.lowPowerPaused", zhHans: "已暂停", en: "Paused")
    }

    static var playbackStarting: String {
        string("playback.status.starting", zhHans: "正在准备播放…", en: "Starting Playback…")
    }

    static var playbackFailed: String {
        string("playback.status.failed", zhHans: "无法播放", en: "Unable to Play")
    }

    static var playbackRetrying: String {
        string("playback.status.retrying", zhHans: "正在恢复播放…", en: "Recovering Playback…")
    }

    static var copyDiagnostics: String {
        string("diagnostics.copy", zhHans: "复制诊断信息", en: "Copy Diagnostics")
    }

    static var openDiagnostics: String {
        string("diagnostics.open", zhHans: "诊断…", en: "Diagnostics…")
    }

    static var retryPlayback: String {
        string("playback.retry", zhHans: "重试播放", en: "Retry Playback")
    }

    static var diagnosticsWindowTitle: String {
        string("diagnostics.window.title", zhHans: "Motionpaper 诊断", en: "Motionpaper Diagnostics")
    }

    static var diagnosticsOverallOK: String {
        string("diagnostics.overall.ok", zhHans: "一切正常", en: "Everything Looks Good")
    }

    static var diagnosticsOverallInfo: String {
        string("diagnostics.overall.info", zhHans: "当前存在状态提示", en: "Status Notice")
    }

    static func diagnosticsOverallWarnings(_ count: Int) -> String {
        String(
            format: string("diagnostics.overall.warnings", zhHans: "发现 %d 项需要注意", en: "%d Item(s) Need Attention"),
            count
        )
    }

    static var diagnosticsOverallError: String {
        string("diagnostics.overall.error", zhHans: "检测到异常", en: "Issue Detected")
    }

    static var diagnosticsPrivacyNotice: String {
        string(
            "diagnostics.privacyNotice",
            zhHans: "诊断报告不包含用户名、个人路径或壁纸文件名，可安全分享。",
            en: "Report excludes usernames, personal paths, and wallpaper filenames."
        )
    }

    static var diagnosticsSectionChecks: String {
        string("diagnostics.section.checks", zhHans: "自动诊断检查", en: "Health Checks")
    }

    static var diagnosticsSectionReport: String {
        string("diagnostics.section.report", zhHans: "诊断报告与近期事件", en: "Diagnostic Report & Recent Events")
    }

    static var diagnosticsRecheck: String {
        string("diagnostics.action.recheck", zhHans: "重新检查", en: "Re-check")
    }

    static var diagnosticsRefreshPlayback: String {
        string("diagnostics.action.refreshPlayback", zhHans: "刷新播放", en: "Refresh Playback")
    }

    static var diagnosticsRefreshLowPowerTooltip: String {
        string(
            "diagnostics.action.refreshLowPowerTooltip",
            zhHans: "低电量模式下自动暂停播放，关闭低电量模式后即可恢复。",
            en: "Playback is paused during Low Power Mode. Disable Low Power Mode to resume."
        )
    }

    static var diagnosticsCopyReport: String {
        string("diagnostics.action.copyReport", zhHans: "复制报告", en: "Copy Report")
    }

    static var diagnosticsCopiedShort: String {
        string("diagnostics.action.copiedShort", zhHans: "已复制", en: "Copied")
    }

    static var diagnosticsExportReport: String {
        string("diagnostics.action.exportReport", zhHans: "导出…", en: "Export…")
    }

    static var diagnosticsReportIssue: String {
        string("diagnostics.action.reportIssue", zhHans: "前往 GitHub 反馈", en: "Report Issue")
    }

    static var diagnosticsOpenWallpaperSettings: String {
        string("diagnostics.action.openWallpaperSettings", zhHans: "打开墙纸设置", en: "Open Wallpaper Settings")
    }

    static var diagnosticsOpenBatterySettings: String {
        string("diagnostics.action.openBatterySettings", zhHans: "打开电池设置", en: "Open Battery Settings")
    }

    static var diagnosticsOpenLoginItemsSettings: String {
        string("diagnostics.action.openLoginItemsSettings", zhHans: "打开登录项设置", en: "Open Login Items")
    }

    static var diagnosticsCheckInterfaceTitle: String {
        string("diagnostics.check.interface.title", zhHans: "系统壁纸接口", en: "Wallpaper Interface")
    }

    static func diagnosticsCheckInterfaceOK(_ resolved: Int, _ total: Int) -> String {
        String(
            format: string("diagnostics.check.interface.ok", zhHans: "Wallpaper.framework 可用（已解析 %d/%d 个符号）", en: "Wallpaper.framework available (%d/%d symbols resolved)"),
            resolved, total
        )
    }

    static var diagnosticsCheckInterfaceMissingFramework: String {
        string("diagnostics.check.interface.missingFramework", zhHans: "未能加载 Wallpaper.framework", en: "Wallpaper.framework is not loaded")
    }

    static func diagnosticsCheckInterfaceMissingSymbols(_ count: Int) -> String {
        String(
            format: string("diagnostics.check.interface.missingSymbols", zhHans: "缺少 %d 个必需的播放符号", en: "Missing %d required playback symbol(s)"),
            count
        )
    }

    static var diagnosticsCheckInterfaceRecommendation: String {
        string(
            "diagnostics.check.interface.recommendation",
            zhHans: "当前 macOS 版本的私有壁纸接口可能已变更。请检查 GitHub 是否有新版本，或复制诊断报告提交 Issue。",
            en: "The private macOS wallpaper interface may have changed on this version. Check GitHub for updates or file an issue with this report."
        )
    }

    static var diagnosticsCheckPlaybackTitle: String {
        string("diagnostics.check.playback.title", zhHans: "播放会话", en: "Playback Session")
    }

    static func diagnosticsCheckPlaybackActive(_ attempts: Int) -> String {
        String(
            format: string("diagnostics.check.playback.active", zhHans: "播放断言已激活（累计获取 %d 次）", en: "Playback assertion is active (%d acquisition(s))"),
            attempts
        )
    }

    static var diagnosticsCheckPlaybackLowPower: String {
        string("diagnostics.check.playback.lowPower", zhHans: "因低电量模式已自动暂停", en: "Paused automatically for Low Power Mode")
    }

    static var diagnosticsCheckPlaybackLowPowerRecommendation: String {
        string(
            "diagnostics.check.playback.lowPowerRecommendation",
            zhHans: "在「系统设置 → 电池」中关闭低电量模式后，Motionpaper 会自动恢复播放。",
            en: "Turn off Low Power Mode in System Settings → Battery to resume playback automatically."
        )
    }

    static var diagnosticsCheckPlaybackNotStarted: String {
        string("diagnostics.check.playback.notStarted", zhHans: "未启动播放（离线诊断检查）", en: "Playback not started (offline check)")
    }

    static var diagnosticsCheckPlaybackStopped: String {
        string("diagnostics.check.playback.stopped", zhHans: "播放当前处于停止状态", en: "Playback is currently stopped")
    }

    static var diagnosticsCheckPlaybackStoppedRecommendation: String {
        string(
            "diagnostics.check.playback.stoppedRecommendation",
            zhHans: "点击「刷新播放」可重新请求动态壁纸播放。",
            en: "Click Refresh Playback to restart dynamic wallpaper playback."
        )
    }

    static var diagnosticsCheckPlaybackStarting: String {
        string("diagnostics.check.playback.starting", zhHans: "正在向系统请求播放断言…", en: "Requesting wallpaper playback assertion…")
    }

    static func diagnosticsCheckPlaybackRetrying(_ failures: Int, _ reason: String) -> String {
        String(
            format: string("diagnostics.check.playback.retrying", zhHans: "正在自动重试（已连续失败 %d 次）：%@", en: "Retrying automatically (%d consecutive failure(s)): %@"),
            failures, reason
        )
    }

    static var diagnosticsCheckPlaybackRetryingRecommendation: String {
        string(
            "diagnostics.check.playback.retryingRecommendation",
            zhHans: "可点击「刷新播放」立即重试；若持续失败，请复制诊断报告并反馈问题。",
            en: "Click Refresh Playback to retry immediately. If this persists, copy the report and file an issue."
        )
    }

    static func diagnosticsCheckPlaybackFailed(_ reason: String) -> String {
        String(
            format: string("diagnostics.check.playback.failed", zhHans: "无法播放：%@", en: "Unable to play: %@"),
            reason
        )
    }

    static var diagnosticsCheckPlaybackFailedRecommendation: String {
        string(
            "diagnostics.check.playback.failedRecommendation",
            zhHans: "该错误无法通过自动重试恢复。请检查上方系统接口状态，并复制诊断报告提交 Issue。",
            en: "This error cannot recover automatically. Check the interface status above and file an issue with this report."
        )
    }

    static var diagnosticsCheckServicesTitle: String {
        string("diagnostics.check.services.title", zhHans: "macOS 墙纸服务", en: "macOS Wallpaper Services")
    }

    static var diagnosticsCheckServicesVideoActive: String {
        string("diagnostics.check.services.videoActive", zhHans: "WallpaperAgent 与动态视频墙纸扩展运行正常", en: "WallpaperAgent and WallpaperVideoExtension are running")
    }

    static func diagnosticsCheckServicesNoVideoExtension(_ extensions: String) -> String {
        String(
            format: string("diagnostics.check.services.noVideoExtension", zhHans: "未检测到动态视频墙纸扩展（当前扩展：%@）", en: "WallpaperVideoExtension is not running (active: %@)"),
            extensions
        )
    }

    static var diagnosticsCheckServicesNoVideoExtensionNone: String {
        string("diagnostics.check.services.noVideoExtensionNone", zhHans: "未检测到动态视频墙纸扩展（WallpaperVideoExtension）", en: "WallpaperVideoExtension is not running")
    }

    static var diagnosticsCheckServicesNoVideoRecommendation: String {
        string(
            "diagnostics.check.services.noVideoRecommendation",
            zhHans: "Motionpaper 仅对 macOS 动态/航拍视频墙纸生效。若壁纸静止，请在「系统设置 → 墙纸」中选择并下载动态视频墙纸。",
            en: "Motionpaper animates macOS aerial/video wallpapers. If your desktop is static, select and download a dynamic video wallpaper in System Settings → Wallpaper."
        )
    }

    static var diagnosticsCheckServicesAgentMissing: String {
        string("diagnostics.check.services.agentMissing", zhHans: "未检测到系统 WallpaperAgent 进程", en: "macOS WallpaperAgent is not running")
    }

    static var diagnosticsCheckServicesAgentMissingRecommendation: String {
        string(
            "diagnostics.check.services.agentMissingRecommendation",
            zhHans: "请尝试打开「系统设置 → 墙纸」重新选择墙纸，或注销并重新登录 macOS。",
            en: "Try opening System Settings → Wallpaper to reselect a wallpaper, or log out and back into macOS."
        )
    }

    static var diagnosticsCheckPowerTitle: String {
        string("diagnostics.check.power.title", zhHans: "电源与散热", en: "Power & Thermal")
    }

    static var diagnosticsCheckPowerOK: String {
        string("diagnostics.check.power.ok", zhHans: "低电量模式已关闭，系统散热正常", en: "Low Power Mode is off and thermal state is nominal")
    }

    static var diagnosticsCheckPowerLowPowerOn: String {
        string("diagnostics.check.power.lowPowerOn", zhHans: "低电量模式已开启", en: "Low Power Mode is enabled")
    }

    static var diagnosticsCheckPowerMismatch: String {
        string("diagnostics.check.power.mismatch", zhHans: "系统低电量状态与应用记录不同步", en: "System Low Power Mode state is out of sync with Motionpaper")
    }

    static var diagnosticsCheckPowerMismatchRecommendation: String {
        string(
            "diagnostics.check.power.mismatchRecommendation",
            zhHans: "尝试切换一次系统低电量模式，或重启 Motionpaper 以重新同步。",
            en: "Toggle Low Power Mode once or relaunch Motionpaper to resynchronize."
        )
    }

    static func diagnosticsCheckPowerThermalWarning(_ state: String) -> String {
        String(
            format: string("diagnostics.check.power.thermalWarning", zhHans: "系统散热压力较高（%@）", en: "Elevated system thermal state (%@)"),
            state
        )
    }

    static var diagnosticsCheckPowerThermalRecommendation: String {
        string(
            "diagnostics.check.power.thermalRecommendation",
            zhHans: "设备温度较高时，macOS 可能会自动降低或暂停动态壁纸帧率。",
            en: "macOS may throttle or pause animated wallpaper rendering while thermal pressure is high."
        )
    }

    static var diagnosticsCheckInstallTitle: String {
        string("diagnostics.check.install.title", zhHans: "安装位置与开机启动", en: "Install Location & Launch at Login")
    }

    static func diagnosticsCheckInstallOK(_ location: String, _ loginStatus: String) -> String {
        String(
            format: string("diagnostics.check.install.ok", zhHans: "位置：%@ · 开机启动：%@", en: "Location: %@ · Launch at Login: %@"),
            location, loginStatus
        )
    }

    static var diagnosticsCheckInstallTranslocated: String {
        string("diagnostics.check.install.translocated", zhHans: "应用正从临时隔离路径或磁盘映像运行", en: "Running from a quarantined translocation path or disk image")
    }

    static var diagnosticsCheckInstallTranslocatedRecommendation: String {
        string(
            "diagnostics.check.install.translocatedRecommendation",
            zhHans: "请将 Motionpaper.app 拖入「应用程序（/Applications）」文件夹后再打开，否则「随开机自动启动」可能无法正常工作。",
            en: "Move Motionpaper.app into /Applications and reopen it; otherwise Launch at Login may not work reliably."
        )
    }

    static func diagnosticsCheckInstallLoginError(_ message: String) -> String {
        String(
            format: string("diagnostics.check.install.loginError", zhHans: "开机启动更改失败：%@", en: "Launch at Login failed: %@"),
            message
        )
    }

    static var diagnosticsCheckInstallNeedsApproval: String {
        string("diagnostics.check.install.needsApproval", zhHans: "开机启动需要在系统设置中允许", en: "Launch at Login requires approval in System Settings")
    }

    static var diagnosticsCheckEnvironmentTitle: String {
        string("diagnostics.check.environment.title", zhHans: "显示器与辅助功能", en: "Displays & Accessibility")
    }

    static func diagnosticsCheckEnvironmentOK(_ count: Int) -> String {
        String(
            format: string("diagnostics.check.environment.ok", zhHans: "已连接 %d 台显示器，未开启「减弱动态效果」", en: "%d display(s) active, Reduce Motion is off"),
            count
        )
    }

    static var diagnosticsCheckEnvironmentNoDisplays: String {
        string("diagnostics.check.environment.noDisplays", zhHans: "未检测到活动显示器", en: "No active displays detected")
    }

    static func diagnosticsCheckEnvironmentReduceMotion(_ count: Int) -> String {
        String(
            format: string("diagnostics.check.environment.reduceMotion", zhHans: "已连接 %d 台显示器，已开启「减弱动态效果」", en: "%d display(s) active, Reduce Motion is enabled"),
            count
        )
    }

    static var diagnosticsCheckEnvironmentReduceMotionRecommendation: String {
        string("diagnostics.check.environment.reduceMotionRecommendation", zhHans: "开启「减弱动态效果」时，macOS 可能会减少部分动态效果。", en: "Reduce Motion can limit animation effects in macOS.")
    }

    static var diagnosticsExportPanelTitle: String {
        string("diagnostics.export.title", zhHans: "导出 Motionpaper 诊断报告", en: "Export Motionpaper Diagnostics Report")
    }

    static var diagnosticsExportFailedAlertTitle: String {
        string("diagnostics.export.failedTitle", zhHans: "导出诊断报告失败", en: "Unable to Export Diagnostics Report")
    }

    static var openRepository: String {
        string("repository.open", zhHans: "打开 GitHub 仓库", en: "Open GitHub Repository")
    }

    static var repositoryFailed: String {
        string("repository.openFailed", zhHans: "无法打开 GitHub", en: "Unable to Open GitHub")
    }

    static var repositoryError: String {
        string("repository.error", zhHans: "请检查默认浏览器，或使用 GitHub Release 提供的应用。",
               en: "Check your default browser or download Motionpaper from GitHub Releases.")
    }

    static var launchAtLogin: String {
        string("login.title", zhHans: "登录时自动启动", en: "Launch at Login")
    }

    static var loginHint: String {
        string("login.hint", zhHans: "登录 macOS 后在后台运行，不打开窗口。", en: "Start in the background without opening a window.")
    }

    static var loginApprovalTooltip: String {
        string("login.approval.tooltip", zhHans: "请在「系统设置 → 通用 → 登录项」中允许 Motionpaper。", en: "Allow Motionpaper in System Settings → General → Login Items.")
    }

    static var editMenu: String {
        string("menu.edit", zhHans: "编辑", en: "Edit")
    }

    static var copy: String {
        string("menu.copy", zhHans: "拷贝", en: "Copy")
    }

    static var selectAll: String {
        string("menu.selectAll", zhHans: "全选", en: "Select All")
    }

    static var windowMenu: String {
        string("menu.window", zhHans: "窗口", en: "Window")
    }

    static var closeWindow: String {
        string("menu.closeWindow", zhHans: "关闭窗口", en: "Close Window")
    }

    static var minimize: String {
        string("menu.minimize", zhHans: "最小化", en: "Minimize")
    }

    static var quitApp: String {
        string("app.quit", zhHans: "退出 Motionpaper", en: "Quit Motionpaper")
    }
}
