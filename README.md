# Motionpaper

Motionpaper 让 macOS 在解锁后，也能播放动态墙纸。

https://github.com/user-attachments/assets/a7f37a3f-f820-462d-8bcb-70760ef02e4a

## 主要特性

- 启动后自动播放系统当前选中的动态墙纸，仅常驻菜单栏、无主窗口、不占程序坞
- **低电量模式** 或 **系统休眠** 时，自动暂停延时墙纸播放
- 内置诊断面板，可随时检查系统壁纸接口与服务状态，支持手动刷新播放以及一键复制/导出诊断报告

## 安装

一键安装到 `/Applications`（最低支持 macOS 14，自动下载预编译包并校验 SHA-256，无需安装 Xcode 或其他开发工具）：

```bash
curl -fsSL https://raw.githubusercontent.com/notCorwin/Motionpaper/master/install.sh | bash
```

卸载：

```bash
curl -fsSL https://raw.githubusercontent.com/notCorwin/Motionpaper/master/install.sh | bash -s -- --uninstall
```

更多选项（指定版本、安装目录、`--from-source` 本地编译等）可运行 `curl -fsSL https://raw.githubusercontent.com/notCorwin/Motionpaper/master/install.sh | bash -s -- --help`。

## 问题反馈

如果遇到问题，可在菜单栏打开「诊断…」查看自检结果与排查建议，并一键复制或导出诊断报告，通过 [GitHub Issues](https://github.com/notCorwin/Motionpaper/issues) 反馈。
