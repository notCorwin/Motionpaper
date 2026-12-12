import Foundation

enum LaunchPresentation: Equatable {
    case mainWindow, background, diagnostics

    init(arguments: [String], event: NSAppleEventDescriptor?) {
        if arguments.contains("--open-diagnostics") {
            self = .diagnostics
        } else if arguments.contains("--background") {
            self = .background
        } else if event?.eventID == kAEOpenApplication,
                  let reason = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue,
                  reason == keyAELaunchedAsLogInItem || reason == keyAELaunchedAsServiceItem {
            self = .background
        } else {
            self = .mainWindow
        }
    }
}
