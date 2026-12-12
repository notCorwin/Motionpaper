import PlaybackCore
import ServiceManagement
import SwiftUI

@MainActor @Observable
final class MainWindowState {
    var playback: PlaybackController.State = .disabled
    var isLowPowerMode = false
    var loginStatus: SMAppService.Status = .notRegistered
    var loginFailure: String?
    var isChangingLogin = false

    var launchAtLogin: Bool {
        loginStatus == .enabled || loginStatus == .requiresApproval
    }

    var status: (title: String, symbol: String, color: Color) {
        switch playback {
        case .enabled: (AppStrings.playbackEnabled, "play.fill", .green)
        case .starting: (AppStrings.playbackStarting, "clock", .accentColor)
        case .disabled where isLowPowerMode: (AppStrings.playbackLowPowerPaused, "pause.fill", .orange)
        case .disabled: (AppStrings.playbackStopped, "stop.fill", .secondary)
        case .retrying: (AppStrings.playbackRetrying, "arrow.clockwise", .orange)
        case .failed: (AppStrings.playbackFailed, "exclamationmark.triangle.fill", .red)
        }
    }
}

struct MainAppView: View {
    enum Action {
        case setLaunchAtLogin(Bool)
        case openDiagnostics, copyDiagnostics, openRepository, runInBackground, quit
        case check(DiagnosticCheck.Action)
    }

    let state: MainWindowState
    let onAction: (Action) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var copied = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                header
                playbackNotice
                settingsSection {
                    settingsRow("photo.on.rectangle", color: .blue, title: AppStrings.wallpaper,
                                detail: AppStrings.wallpaperHint) {
                        Button(AppStrings.wallpaperSettings) { onAction(.check(.openWallpaperSettings)) }
                    }
                    Divider().padding(.leading, 52)
                    loginRow
                }
                settingsSection {
                    settingsRow("waveform.path.ecg", color: .teal, title: AppStrings.support) {
                        Button(AppStrings.openDiagnostics) { onAction(.openDiagnostics) }
                        Button {
                            onAction(.openRepository)
                        } label: {
                            HStack(spacing: 4) {
                                Text("GitHub")
                                Image(systemName: "arrow.up.right").font(.caption.bold()).accessibilityHidden(true)
                            }
                        }
                        .help(AppStrings.openRepository)
                    }
                }
                Text(AppStrings.backgroundHint)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
            Divider()
            HStack {
                Button(AppStrings.quitApp) { onAction(.quit) }
                Spacer()
                Button(AppStrings.runInBackground) { onAction(.runInBackground) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(.bar)
        }
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 58, height: 58)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Motionpaper").font(.title2.weight(.semibold))
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        let commit = Bundle.main.object(forInfoDictionaryKey: "MotionpaperCommit") as? String
                        Text(verbatim: version).font(.callout).foregroundStyle(.secondary)
                            .help(commit.map { AppStrings.commitTooltip(String($0.prefix(12))) } ?? version)
                    }
                }
                Text(AppStrings.appSummary).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            let status = state.status
            HStack(spacing: 5) {
                Image(systemName: status.symbol).font(.caption2.bold()).accessibilityHidden(true)
                Text(status.title).font(.callout.weight(.medium))
            }
            .foregroundStyle(statusTextColor(status.color))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(status.color.opacity(0.13), in: Capsule())
            .fixedSize()
            .accessibilityElement(children: .combine)
        }
    }

    private func statusTextColor(_ color: Color) -> Color {
        guard colorScheme == .light else { return color }
        return Color(nsColor: NSColor(color).blended(withFraction: 0.44, of: .black) ?? .labelColor)
    }

    @ViewBuilder private var playbackNotice: some View {
        switch state.playback {
        case .disabled where state.isLowPowerMode:
            notice(AppStrings.diagnosticsRefreshLowPowerTooltip) {
                Button(AppStrings.diagnosticsOpenBatterySettings) { onAction(.check(.openBatterySettings)) }
            }
        case .failed(let message), .retrying(let message):
            recoveryNotice(message)
        default:
            EmptyView()
        }
    }

    private func recoveryNotice(_ message: String) -> some View {
        notice(message) {
            Button(AppStrings.retryPlayback) { onAction(.check(.refreshPlayback)) }
            Button(copied ? AppStrings.diagnosticsCopiedShort : AppStrings.copyDiagnostics) {
                onAction(.copyDiagnostics)
                copied = true
            }
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                copied = false
            }
            .onDisappear { copied = false }
        }
    }

    private func notice(_ message: String, @ViewBuilder actions: () -> some View) -> some View {
        HStack(spacing: 10) {
            Text(message).font(.callout).lineLimit(3).help(message)
            Spacer(minLength: 0)
            HStack(spacing: 8, content: actions).fixedSize()
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
    }

    private var loginRow: some View {
        VStack(alignment: .leading, spacing: 0) {
            settingsRow("power", color: .purple, title: AppStrings.launchAtLogin,
                        detail: state.loginStatus == .requiresApproval ? AppStrings.loginApprovalTooltip : AppStrings.loginHint) {
                if state.loginStatus == .requiresApproval {
                    Button(AppStrings.diagnosticsOpenLoginItemsSettings) { onAction(.check(.openLoginItemsSettings)) }
                }
                Toggle(AppStrings.launchAtLogin, isOn: Binding(
                    get: { state.launchAtLogin },
                    set: { onAction(.setLaunchAtLogin($0)) }
                ))
                .labelsHidden().toggleStyle(.switch)
                .disabled(state.isChangingLogin)
            }
            if let failure = state.loginFailure {
                Text(AppStrings.diagnosticsCheckInstallLoginError(failure))
                    .font(.callout).foregroundStyle(.red).lineLimit(3).help(failure)
                    .padding(.leading, 52).padding(.trailing, 14).padding(.bottom, 10)
            }
        }
    }

    private func settingsSection<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return VStack(spacing: 0, content: content)
            .background(Color(nsColor: .controlBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1))
    }

    private func settingsRow<Controls: View>(_ symbol: String, color: Color, title: String,
                                             detail: String? = nil, @ViewBuilder controls: () -> Controls) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            HStack(spacing: 8, content: controls).fixedSize()
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
    }
}
