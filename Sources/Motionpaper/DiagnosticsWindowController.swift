import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class DiagnosticsWindowController: NSWindowController {
    private let reportProvider: @MainActor () -> DiagnosticsReport
    private let onRefreshPlayback: @MainActor () -> Void
    private let onCopyReport: @MainActor (DiagnosticsReport) -> Void
    private let onExportReport: @MainActor (DiagnosticsReport, URL) -> Void
    private let onReportIssue: @MainActor (DiagnosticsReport) -> Void
    private let onCheckAction: @MainActor (DiagnosticCheck.Action) -> Void

    private var currentReport: DiagnosticsReport?
    private var copiedFeedbackTask: Task<Void, Never>?

    private let headerIconView = NSImageView()
    private let headerTitleLabel = NSTextField(labelWithString: "")
    private let headerSubtitleLabel = NSTextField(labelWithString: "")
    private let privacyLabel = NSTextField(labelWithString: "")
    private let checksStackView = NSStackView()
    private let reportTextView = NSTextView()
    private let recheckButton = NSButton(title: "", target: nil, action: nil)
    private let refreshPlaybackButton = NSButton(title: "", target: nil, action: nil)
    private let reportIssueButton = NSButton(title: "", target: nil, action: nil)
    private let exportButton = NSButton(title: "", target: nil, action: nil)
    private let copyButton = NSButton(title: "", target: nil, action: nil)
    private var checkActionMap: [ObjectIdentifier: DiagnosticCheck.Action] = [:]

    init(
        reportProvider: @escaping @MainActor () -> DiagnosticsReport,
        onRefreshPlayback: @escaping @MainActor () -> Void,
        onCopyReport: @escaping @MainActor (DiagnosticsReport) -> Void,
        onExportReport: @escaping @MainActor (DiagnosticsReport, URL) -> Void,
        onReportIssue: @escaping @MainActor (DiagnosticsReport) -> Void,
        onCheckAction: @escaping @MainActor (DiagnosticCheck.Action) -> Void
    ) {
        self.reportProvider = reportProvider
        self.onRefreshPlayback = onRefreshPlayback
        self.onCopyReport = onCopyReport
        self.onExportReport = onExportReport
        self.onReportIssue = onReportIssue
        self.onCheckAction = onCheckAction

        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 620),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: true
        )
        window.title = AppStrings.diagnosticsWindowTitle
        window.minSize = NSSize(width: 520, height: 480)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.center()

        super.init(window: window)
        setupUI(in: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func refreshIfVisible() {
        guard window?.isVisible == true else { return }
        refresh()
    }

    func refresh() {
        let report = reportProvider()
        currentReport = report
        render(report)
    }

    private func setupUI(in window: NSWindow) {
        let contentView = NSView()
        contentView.translatesAutoresizingMaskIntoConstraints = false
        window.contentView = contentView

        // Header
        headerIconView.imageScaling = .scaleProportionallyUpOrDown
        headerIconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            headerIconView.widthAnchor.constraint(equalToConstant: 32),
            headerIconView.heightAnchor.constraint(equalToConstant: 32),
        ])

        headerTitleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        headerTitleLabel.textColor = .labelColor
        headerSubtitleLabel.font = .systemFont(ofSize: 12)
        headerSubtitleLabel.textColor = .secondaryLabelColor
        privacyLabel.font = .systemFont(ofSize: 11)
        privacyLabel.textColor = .tertiaryLabelColor
        privacyLabel.stringValue = AppStrings.diagnosticsPrivacyNotice

        let headerTextStack = NSStackView(views: [headerTitleLabel, headerSubtitleLabel, privacyLabel])
        headerTextStack.orientation = .vertical
        headerTextStack.alignment = .leading
        headerTextStack.spacing = 2

        let headerStack = NSStackView(views: [headerIconView, headerTextStack])
        headerStack.orientation = .horizontal
        headerStack.alignment = .centerY
        headerStack.spacing = 12
        headerStack.translatesAutoresizingMaskIntoConstraints = false

        // Health Checks section
        let checksHeaderLabel = NSTextField(labelWithString: AppStrings.diagnosticsSectionChecks)
        checksHeaderLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        checksHeaderLabel.textColor = .secondaryLabelColor
        checksHeaderLabel.translatesAutoresizingMaskIntoConstraints = false

        let checksBox = NSBox()
        checksBox.boxType = .custom
        checksBox.cornerRadius = 8
        checksBox.borderWidth = 1
        checksBox.borderColor = .separatorColor
        checksBox.fillColor = .controlBackgroundColor
        checksBox.titlePosition = .noTitle
        checksBox.contentViewMargins = NSSize(width: 12, height: 10)
        checksBox.translatesAutoresizingMaskIntoConstraints = false

        checksStackView.orientation = .vertical
        checksStackView.alignment = .leading
        checksStackView.spacing = 8
        checksStackView.translatesAutoresizingMaskIntoConstraints = false
        if let boxContent = checksBox.contentView {
            boxContent.addSubview(checksStackView)
            NSLayoutConstraint.activate([
                checksStackView.topAnchor.constraint(equalTo: boxContent.topAnchor),
                checksStackView.leadingAnchor.constraint(equalTo: boxContent.leadingAnchor),
                checksStackView.trailingAnchor.constraint(equalTo: boxContent.trailingAnchor),
                checksStackView.bottomAnchor.constraint(equalTo: boxContent.bottomAnchor),
            ])
        }

        // Report section
        let reportHeaderLabel = NSTextField(labelWithString: AppStrings.diagnosticsSectionReport)
        reportHeaderLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        reportHeaderLabel.textColor = .secondaryLabelColor
        reportHeaderLabel.translatesAutoresizingMaskIntoConstraints = false

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = .bezelBorder
        scrollView.autohidesScrollers = true
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        reportTextView.isEditable = false
        reportTextView.isSelectable = true
        reportTextView.isRichText = false
        reportTextView.usesFindBar = true
        reportTextView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        reportTextView.textColor = .labelColor
        reportTextView.backgroundColor = .textBackgroundColor
        reportTextView.textContainerInset = NSSize(width: 8, height: 8)
        reportTextView.isVerticallyResizable = true
        reportTextView.isHorizontallyResizable = false
        reportTextView.autoresizingMask = [.width]
        reportTextView.textContainer?.widthTracksTextView = true
        scrollView.documentView = reportTextView

        // Footer buttons
        recheckButton.title = AppStrings.diagnosticsRecheck
        recheckButton.bezelStyle = .rounded
        recheckButton.target = self
        recheckButton.action = #selector(handleRecheck)

        refreshPlaybackButton.title = AppStrings.diagnosticsRefreshPlayback
        refreshPlaybackButton.bezelStyle = .rounded
        refreshPlaybackButton.target = self
        refreshPlaybackButton.action = #selector(handleRefreshPlayback)

        reportIssueButton.title = AppStrings.diagnosticsReportIssue
        reportIssueButton.bezelStyle = .rounded
        reportIssueButton.target = self
        reportIssueButton.action = #selector(handleReportIssue)

        exportButton.title = AppStrings.diagnosticsExportReport
        exportButton.bezelStyle = .rounded
        exportButton.target = self
        exportButton.action = #selector(handleExport)

        copyButton.title = AppStrings.diagnosticsCopyReport
        copyButton.bezelStyle = .rounded
        copyButton.keyEquivalent = "\r"
        copyButton.target = self
        copyButton.action = #selector(handleCopy)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let footerStack = NSStackView(views: [
            recheckButton,
            refreshPlaybackButton,
            spacer,
            reportIssueButton,
            exportButton,
            copyButton,
        ])
        footerStack.orientation = .horizontal
        footerStack.alignment = .centerY
        footerStack.spacing = 8
        footerStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(headerStack)
        contentView.addSubview(checksHeaderLabel)
        contentView.addSubview(checksBox)
        contentView.addSubview(reportHeaderLabel)
        contentView.addSubview(scrollView)
        contentView.addSubview(footerStack)

        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            headerStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            headerStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),

            checksHeaderLabel.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 14),
            checksHeaderLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            checksHeaderLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),

            checksBox.topAnchor.constraint(equalTo: checksHeaderLabel.bottomAnchor, constant: 6),
            checksBox.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            checksBox.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),

            reportHeaderLabel.topAnchor.constraint(equalTo: checksBox.bottomAnchor, constant: 14),
            reportHeaderLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            reportHeaderLabel.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),

            scrollView.topAnchor.constraint(equalTo: reportHeaderLabel.bottomAnchor, constant: 6),
            scrollView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            scrollView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 150),

            footerStack.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 14),
            footerStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 18),
            footerStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -18),
            footerStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -16),
        ])
    }

    private func render(_ report: DiagnosticsReport) {
        let severity = report.overallSeverity
        let (symbolName, tintColor, titleText): (String, NSColor, String) = switch severity {
        case .ok:
            ("checkmark.shield.fill", .systemGreen, AppStrings.diagnosticsOverallOK)
        case .info:
            ("info.circle.fill", .systemBlue, AppStrings.diagnosticsOverallInfo)
        case .warning:
            ("exclamationmark.triangle.fill", .systemOrange, AppStrings.diagnosticsOverallWarnings(report.warningAndErrorCount))
        case .error:
            ("xmark.octagon.fill", .systemRed, AppStrings.diagnosticsOverallError)
        }

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 24, weight: .medium)
        headerIconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: titleText)?
            .withSymbolConfiguration(symbolConfig)
        headerIconView.contentTintColor = tintColor
        headerTitleLabel.stringValue = titleText
        headerSubtitleLabel.stringValue = "Motionpaper \(report.appVersion) · \(report.macOSVersion) · \(report.architecture)"

        // Rebuild health check rows
        for view in checksStackView.arrangedSubviews {
            checksStackView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        checkActionMap.removeAll()

        let checks = report.checks
        for (index, check) in checks.enumerated() {
            let row = makeCheckRow(check)
            checksStackView.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: checksStackView.widthAnchor).isActive = true
            if index < checks.count - 1 {
                let divider = NSBox()
                divider.boxType = .separator
                divider.translatesAutoresizingMaskIntoConstraints = false
                checksStackView.addArrangedSubview(divider)
                divider.widthAnchor.constraint(equalTo: checksStackView.widthAnchor).isActive = true
            }
        }

        reportTextView.string = report.formattedText

        refreshPlaybackButton.isEnabled = !report.isLowPowerMode
        refreshPlaybackButton.toolTip = report.isLowPowerMode ? AppStrings.diagnosticsRefreshLowPowerTooltip : nil
    }

    private func makeCheckRow(_ check: DiagnosticCheck) -> NSView {
        let (symbolName, color): (String, NSColor) = switch check.severity {
        case .ok: ("checkmark.circle.fill", .systemGreen)
        case .info: ("info.circle.fill", .systemBlue)
        case .warning: ("exclamationmark.triangle.fill", .systemOrange)
        case .error: ("xmark.circle.fill", .systemRed)
        }

        let iconView = NSImageView()
        iconView.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: check.severity.reportTag)
        iconView.contentTintColor = color
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
        ])

        let titleLabel = NSTextField(labelWithString: check.title)
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .labelColor

        let summaryLabel = NSTextField(wrappingLabelWithString: check.summary)
        summaryLabel.font = .systemFont(ofSize: 12)
        summaryLabel.textColor = .labelColor
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [titleLabel, summaryLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        if let recommendation = check.recommendation {
            let recLabel = NSTextField(wrappingLabelWithString: recommendation)
            recLabel.font = .systemFont(ofSize: 11)
            recLabel.textColor = .secondaryLabelColor
            recLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            textStack.addArrangedSubview(recLabel)
        }

        let rowStack = NSStackView(views: [iconView, textStack])
        rowStack.orientation = .horizontal
        rowStack.alignment = .top
        rowStack.spacing = 8
        rowStack.translatesAutoresizingMaskIntoConstraints = false

        if let action = check.action {
            let buttonTitle: String = switch action {
            case .refreshPlayback: AppStrings.diagnosticsRefreshPlayback
            case .openWallpaperSettings: AppStrings.diagnosticsOpenWallpaperSettings
            case .openBatterySettings: AppStrings.diagnosticsOpenBatterySettings
            case .openLoginItemsSettings: AppStrings.diagnosticsOpenLoginItemsSettings
            }
            let actionButton = NSButton(title: buttonTitle, target: self, action: #selector(handleCheckAction(_:)))
            actionButton.bezelStyle = .rounded
            actionButton.controlSize = .small
            actionButton.font = .systemFont(ofSize: 11)
            actionButton.setContentHuggingPriority(.required, for: .horizontal)
            actionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
            checkActionMap[ObjectIdentifier(actionButton)] = action
            rowStack.addArrangedSubview(actionButton)
        }

        return rowStack
    }

    @objc private func handleRecheck() {
        refresh()
    }

    @objc private func handleRefreshPlayback() {
        onRefreshPlayback()
        refresh()
    }

    @objc private func handleCopy() {
        let report = currentReport ?? reportProvider()
        currentReport = report
        onCopyReport(report)
        showCopiedFeedback()
    }

    @objc private func handleExport() {
        let report = currentReport ?? reportProvider()
        currentReport = report
        let panel = NSSavePanel()
        panel.title = AppStrings.diagnosticsExportPanelTitle
        panel.allowedContentTypes = [.plainText]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = Self.defaultExportFilename(for: report.generatedAt)
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try report.formattedText.write(to: url, atomically: true, encoding: .utf8)
                    self.onExportReport(report, url)
                    self.refresh()
                } catch {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = AppStrings.diagnosticsExportFailedAlertTitle
                    alert.informativeText = error.localizedDescription
                    alert.beginSheetModal(for: window)
                }
            }
        }
    }

    @objc private func handleReportIssue() {
        let report = currentReport ?? reportProvider()
        currentReport = report
        onReportIssue(report)
        showCopiedFeedback()
    }

    @objc private func handleCheckAction(_ sender: NSButton) {
        guard let action = checkActionMap[ObjectIdentifier(sender)] else { return }
        onCheckAction(action)
        refresh()
    }

    private func showCopiedFeedback() {
        copiedFeedbackTask?.cancel()
        copyButton.title = AppStrings.diagnosticsCopiedShort
        copiedFeedbackTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(2)) }
            catch { return }
            self?.copyButton.title = AppStrings.diagnosticsCopyReport
        }
    }

    static func defaultExportFilename(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "motionpaper-diagnostics-\(formatter.string(from: date)).txt"
    }
}
