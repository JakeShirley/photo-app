import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow!
    private var root: RootViewController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMenu()

        root = RootViewController()
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Photo App"
        window.contentViewController = root
        window.setContentSize(NSSize(width: 1280, height: 820))
        window.minSize = NSSize(width: 600, height: 400)
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.center()
        window.setFrameAutosaveName("MainWindow")
        window.delegate = root
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func buildMenu() -> NSMenu {
        let main = NSMenu()

        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem()
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector?, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }

        submenu("Photo App", [
            item("About Photo App", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), ""),
            .separator(),
            item("Gemini API Key…", #selector(RootViewController.setGeminiKey(_:)), ""),
            .separator(),
            item("Hide Photo App", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:)), ""),
            .separator(),
            item("Quit Photo App", #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu("File", [
            item("Add Folder…", #selector(RootViewController.addFolder(_:)), "o"),
            item("Remove Folder from List", #selector(RootViewController.removeFolder(_:)), ""),
            item("Reload Folder", #selector(RootViewController.reloadFolder(_:)), "r"),
            item("Copy Photo", #selector(ViewerView.copyPhoto(_:)), ""),
            item("Show in Finder", #selector(RootViewController.showInFinder(_:)), "r", [.command, .shift]),
            .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        submenu("Edit", [
            item("Undo Move to Trash", #selector(RootViewController.undoTrash(_:)), "z"),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            .separator(),
            item("Add to Favorites", #selector(RootViewController.toggleFavorite(_:)), "d"),
            item("Move to Trash", #selector(RootViewController.trashSelection(_:)), "\u{8}"),
            item("Select All", #selector(NSResponder.selectAll(_:)), "a"),
        ])
        submenu("View", [
            item("Open Viewer", #selector(RootViewController.openViewer(_:)), "\r"),
            item("Larger Thumbnails", #selector(RootViewController.largerThumbnails(_:)), "="),
            item("Smaller Thumbnails", #selector(RootViewController.smallerThumbnails(_:)), "-"),
            item("Identify", #selector(RootViewController.lookUp(_:)), "l"),
            .separator(),
            item("Actual Size", #selector(RootViewController.actualSize(_:)), "0"),
            item("Zoom to Fit", #selector(RootViewController.zoomToFit(_:)), "9"),
            .separator(),
            item("Panorama Stitching", #selector(RootViewController.togglePanoramaMode(_:)), "p", [.command, .option]),
            .separator(),
            item("Toggle Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control]),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        windowMenu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:)), ""))
        let windowHolder = NSMenuItem()
        windowHolder.submenu = windowMenu
        main.addItem(windowHolder)
        NSApp.windowsMenu = windowMenu

        return main
    }
}
