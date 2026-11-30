# Motionpaper

[下载最新版](https://github.com/notCorwin/Motionpaper/releases/latest) · [反馈问题](https://github.com/notCorwin/Motionpaper/issues) · [English](README.en.md)

Motionpaper 让 macOS 在解锁后，也能播放动态墙纸。

https://github.com/user-attachments/assets/a7f37a3f-f820-462d-8bcb-70760ef02e4a

## 主要特性

- 启动后自动播放系统当前选中的动态墙纸，仅常驻菜单栏、无主窗口、不占程序坞
- 自动感知**低电量模式**（开启时自动暂停，关闭后自动恢复）与**系统休眠唤醒**（唤醒后自动续期墙纸播放状态）
- 支持简体中文与英文界面，跟随系统语言自动切换
- 内置安全自动更新（原子替换 + 启动确认 + 失败自动回滚，支持可选 Ed25519 更新源签名校验）
- 播放或更新异常时支持一键复制结构化诊断信息，方便反馈问题

## 开始使用

需要 macOS 15 或更高版本。macOS 26、27 尚未实机验证。

1. 打开 [下载页面](https://github.com/notCorwin/Motionpaper/releases/latest)，在 Assets 里选 `.dmg`
2. 打开安装包，把 Motionpaper 拖进「应用程序」
3. 从「启动台」打开 Motionpaper，菜单栏出现 **M** 图标即成功。

Motionpaper 没有主窗口，也不会出现在程序坞。

### 无法打开？

当前安装包尚未经过 Apple 公证。如果提示无法验证开发者，可按照 [Apple 官方指引](https://support.apple.com/zh-cn/102445)，在「系统设置 → 隐私与安全性」中选择「仍要打开」。

### 其它问题

如果遇到其它问题，可在菜单栏异常状态下点击「复制诊断信息」，并通过 [GitHub Issues](https://github.com/notCorwin/Motionpaper/issues) 反馈。
