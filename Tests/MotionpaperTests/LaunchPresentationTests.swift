import Foundation
import Testing
@testable import Motionpaper

private func applicationEvent(_ id: AEEventID = kAEOpenApplication, reason: OSType? = nil) -> NSAppleEventDescriptor {
    let event = NSAppleEventDescriptor(
        eventClass: kCoreEventClass, eventID: id, targetDescriptor: nil,
        returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID)
    )
    if let reason {
        event.setParam(NSAppleEventDescriptor(enumCode: reason), forKeyword: keyAEPropData)
    }
    return event
}

@Test
func manualLaunchShowsMainWindow() {
    #expect(LaunchPresentation(arguments: [], event: nil) == .mainWindow)
    #expect(LaunchPresentation(arguments: [], event: applicationEvent()) == .mainWindow)
    let reopen = applicationEvent(kAEReopenApplication, reason: keyAELaunchedAsLogInItem)
    #expect(LaunchPresentation(arguments: [], event: reopen) == .mainWindow)
}

@Test
func automaticAndBackgroundLaunchesStayHidden() {
    for reason in [keyAELaunchedAsLogInItem, keyAELaunchedAsServiceItem] {
        #expect(LaunchPresentation(arguments: [], event: applicationEvent(reason: reason)) == .background)
    }
    #expect(LaunchPresentation(arguments: ["--background"], event: applicationEvent()) == .background)
}

@Test
func explicitDiagnosticsTakesPrecedenceOverBackgroundLaunch() {
    let login = applicationEvent(reason: keyAELaunchedAsLogInItem)
    #expect(LaunchPresentation(arguments: ["--open-diagnostics"], event: nil) == .diagnostics)
    #expect(LaunchPresentation(arguments: ["--background", "--open-diagnostics"], event: login) == .diagnostics)
}
