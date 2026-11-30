# Motionpaper

[Download Latest](https://github.com/notCorwin/Motionpaper/releases/latest) · [Report an Issue](https://github.com/notCorwin/Motionpaper/issues) · [简体中文](README.md)

Motionpaper keeps macOS dynamic aerial wallpapers playing after you unlock your Mac.

https://github.com/user-attachments/assets/a7f37a3f-f820-462d-8bcb-70760ef02e4a

## Features

- Automatically keeps macOS dynamic wallpapers playing from the menu bar — no main window and no Dock icon
- Aware of **Low Power Mode** (automatically pauses while enabled and resumes when disabled) and **system/display wake** (refreshes the wallpaper playback assertion after waking)
- Localized in English and Simplified Chinese, following your macOS language settings
- Built-in transactional auto-updates (atomic bundle swap, post-launch verification, automatic rollback, and optional Ed25519 update feed signature verification)
- One-click **Copy Diagnostics** in the menu bar whenever playback or updates fail

## Getting Started

Requires macOS 15 or later (Universal binary for Apple Silicon and Intel Macs). macOS 26 and 27 have not yet been verified on physical hardware.

1. Open the [Releases page](https://github.com/notCorwin/Motionpaper/releases/latest) and download the `.dmg` asset
2. Open the disk image and drag **Motionpaper** into **Applications**
3. Launch Motionpaper — an **M** icon appears in your menu bar when it is running

Motionpaper has no main window and does not appear in the Dock.

### Can't open the app?

Motionpaper is not yet notarized by Apple. If macOS says the developer cannot be verified, follow [Apple's instructions](https://support.apple.com/en-us/102445) and choose **Open Anyway** in **System Settings → Privacy & Security**.

### Need help?

If playback or updating fails, open the menu bar icon, click **Copy Diagnostics**, and attach the report to a [GitHub Issue](https://github.com/notCorwin/Motionpaper/issues).
