import AppKit

extension AppDelegate {
    func applicationMenu() -> NSMenu {
        let menu = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let submenu = NSMenu(title: title)
            item.submenu = submenu
            menu.addItem(item)
            return submenu
        }

        let app = submenu("Motionpaper")
        app.addItem(withTitle: AppStrings.runInBackground, action: #selector(runInBackground), keyEquivalent: "h").target = self
        app.addItem(.separator())
        app.addItem(withTitle: AppStrings.quitApp, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let edit = submenu(AppStrings.editMenu)
        edit.addItem(withTitle: AppStrings.copy, action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: AppStrings.selectAll, action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let window = submenu(AppStrings.windowMenu)
        window.addItem(withTitle: AppStrings.closeWindow, action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: AppStrings.minimize, action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        NSApp.windowsMenu = window
        return menu
    }
}
