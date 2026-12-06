import Foundation

enum AppStrings {
    static func string(_ key: String, zhHans: String, en: String) -> String {
        let sentinel = "\u{0000}\(key)\u{0000}"
        let resolved = Bundle.main.localizedString(forKey: key, value: sentinel, table: nil)
        if resolved != sentinel { return resolved }
        let prefersChinese = Locale.preferredLanguages.first?.lowercased().hasPrefix("zh") ?? false
        return prefersChinese ? zhHans : en
    }

    static func version(_ version: String) -> String {
        String(format: string("app.version", zhHans: "Motionpaper %@", en: "Motionpaper %@"), version)
    }

    static func commitTooltip(_ shortCommit: String) -> String {
        String(format: string("app.version.commitTooltip", zhHans: "当前提交：%@", en: "Current commit: %@"), shortCommit)
    }

    static var playbackStopped: String {
        string("playback.status.stopped", zhHans: "播放已停止", en: "Playback Stopped")
    }

    static var playbackLowPowerPaused: String {
        string("playback.status.lowPowerPaused", zhHans: "低电量模式已暂停", en: "Paused for Low Power Mode")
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

    static var diagnosticsCopied: String {
        string("diagnostics.copied", zhHans: "已复制诊断信息", en: "Diagnostics Copied")
    }

    static var openRepository: String {
        string("repository.open", zhHans: "打开 GitHub 仓库", en: "Open GitHub Repository")
    }

    static var openRepositoryFailedRetry: String {
        string("repository.openFailedRetry", zhHans: "无法打开仓库，重试", en: "Unable to Open Repository — Retry")
    }

    static var repositoryError: String {
        string("repository.error", zhHans: "请检查默认浏览器，或使用 GitHub Release 提供的应用。",
               en: "Check your default browser or download Motionpaper from GitHub Releases.")
    }

    static var launchAtLoginEnabled: String {
        string("login.status.enabled", zhHans: "随开机自动启动：是", en: "Launch at Login: On")
    }

    static var launchAtLoginDisabled: String {
        string("login.status.disabled", zhHans: "随开机自动启动：否", en: "Launch at Login: Off")
    }

    static var launchAtLoginRequiresApproval: String {
        string("login.status.requiresApproval", zhHans: "随开机自动启动：等待允许", en: "Launch at Login: Needs Approval")
    }

    static var launchAtLoginFailedRetry: String {
        string("login.status.failedRetry", zhHans: "随开机自动启动：更改失败，重试", en: "Launch at Login: Failed — Retry")
    }

    static var loginApprovalOpenSettings: String {
        string("login.approval.openSettings", zhHans: "在系统设置中允许开机启动", en: "Allow Launch at Login in System Settings")
    }

    static var loginApprovalTooltip: String {
        string("login.approval.tooltip",
               zhHans: "请在系统设置的「通用 → 登录项与扩展」中允许 Motionpaper；再次点击可取消。",
               en: "Allow Motionpaper in System Settings → General → Login Items & Extensions; click again to cancel.")
    }

    static var quitApp: String {
        string("app.quit", zhHans: "退出 Motionpaper", en: "Quit Motionpaper")
    }
}
