import AppKit
import SwiftUI

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var viewerController: ViewerWindowController?
    private var settingsWindow: NSWindow?
    private var sortSubmenu: NSMenu?
    private var slideshowMenuItem: NSMenuItem?
    private var didOpenFileOnLaunch = false

    public func applicationDidFinishLaunching(_ notification: Notification) {
        setupMainMenu()

        // Pre-warm the Core ML Neural Engine model in the background if selected
        if AppSettings.shared.upscaleFilter == .neuralEngine,
           let modelURL = CoreMLModelManager.shared.activeModelURL {
            Task(priority: .utility) {
                await CoreMLUpscaler.shared.warmUp(modelURL: modelURL)
            }
        }

        let controller = makeViewerController()

        // Support opening a file passed via CLI arguments (e.g. `MinimalistViewer /path/to/photo.jpg`)
        let cliFiles = CommandLine.arguments.dropFirst().compactMap { arg -> URL? in
            guard !arg.hasPrefix("-") else { return nil }
            let url = URL(fileURLWithPath: arg)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }

        if let first = cliFiles.first {
            didOpenFileOnLaunch = true
            controller.open(url: first, launchMode: true)
        } else if !didOpenFileOnLaunch {
            // Give Finder's application(_:open:) a brief tick if launched via double-click
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, !self.didOpenFileOnLaunch else { return }
                controller.showWindow(nil)
                controller.window?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        guard let first = urls.first(where: { SupportedImageTypes.isSupported(url: $0) }) ?? urls.first else {
            return
        }
        let isInitialLaunch = !didOpenFileOnLaunch
        didOpenFileOnLaunch = true
        let controller = makeViewerController()
        controller.open(url: first, launchMode: isInitialLaunch)
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func makeViewerController() -> ViewerWindowController {
        if let existing = viewerController {
            return existing
        }
        let controller = ViewerWindowController()
        controller.onOpenFileRequested = { [weak self] in
            self?.openDocument(nil)
        }
        controller.onOpenSettingsRequested = { [weak self] in
            self?.openSettings(nil)
        }
        self.viewerController = controller
        return controller
    }

    // MARK: - Actions

    @objc public func openDocument(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = SupportedImageTypes.contentTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = "Choose an image to view"

        if panel.runModal() == .OK, let url = panel.url {
            didOpenFileOnLaunch = true
            let controller = makeViewerController()
            controller.open(url: url, launchMode: false)
        }
    }

    @objc public func openSettings(_ sender: Any?) {
        if let window = settingsWindow {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(rootView: SettingsView())
        let window = NSWindow(contentViewController: hosting)
        window.title = "Minimalist Viewer Settings"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        self.settingsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc public func toggleFullScreenMenu(_ sender: Any?) {
        viewerController?.toggleInstantFullScreen()
    }

    @objc public func nextImageMenu(_ sender: Any?) {
        viewerController?.showNextImage()
    }

    @objc public func previousImageMenu(_ sender: Any?) {
        viewerController?.showPreviousImage()
    }

    @objc public func firstImageMenu(_ sender: Any?) {
        viewerController?.showFirstImage()
    }

    @objc public func lastImageMenu(_ sender: Any?) {
        viewerController?.showLastImage()
    }

    @objc public func deleteImageMenu(_ sender: Any?) {
        viewerController?.deleteCurrentImage()
    }

    @objc public func undoDeleteMenu(_ sender: Any?) {
        viewerController?.undoLastDelete()
    }

    @objc public func copyImageMenu(_ sender: Any?) {
        viewerController?.copyCurrentImageToClipboard()
    }

    @objc public func revealInFinderMenu(_ sender: Any?) {
        viewerController?.revealCurrentImageInFinder()
    }

    @objc public func saveProcessedImageMenu(_ sender: Any?) {
        viewerController?.saveProcessedImage()
    }

    @objc public func rotateCWMenu(_ sender: Any?) {
        viewerController?.rotateImage(quarterTurnsDelta: 1)
    }

    @objc public func rotateCCWMenu(_ sender: Any?) {
        viewerController?.rotateImage(quarterTurnsDelta: -1)
    }

    @objc public func flipHorizontalMenu(_ sender: Any?) {
        viewerController?.toggleFlipHorizontal()
    }

    @objc public func flipVerticalMenu(_ sender: Any?) {
        viewerController?.toggleFlipVertical()
    }

    @objc public func selectSortFieldMenu(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String,
           let field = FolderSortField(rawValue: raw) {
            AppSettings.shared.shuffleFolderOrder = false
            AppSettings.shared.folderSortField = field
        }
    }

    @objc public func selectSortDirectionMenu(_ sender: NSMenuItem) {
        if let ascending = sender.representedObject as? Bool {
            AppSettings.shared.shuffleFolderOrder = false
            AppSettings.shared.folderSortAscending = ascending
        }
    }

    @objc public func toggleShuffleMenu(_ sender: Any?) {
        viewerController?.toggleShuffle()
    }

    @objc public func toggleSlideshowMenu(_ sender: Any?) {
        viewerController?.toggleSlideshow()
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === sortSubmenu {
            let settings = AppSettings.shared
            for item in menu.items {
                if item.action == #selector(toggleShuffleMenu(_:)) {
                    item.state = settings.shuffleFolderOrder ? .on : .off
                } else if let raw = item.representedObject as? String,
                          let field = FolderSortField(rawValue: raw) {
                    item.state = (!settings.shuffleFolderOrder && settings.folderSortField == field) ? .on : .off
                } else if let asc = item.representedObject as? Bool {
                    item.title = settings.folderSortField.directionLabel(ascending: asc)
                    item.state = (!settings.shuffleFolderOrder && settings.folderSortAscending == asc) ? .on : .off
                }
            }
        } else if let slideItem = slideshowMenuItem, menu.items.contains(slideItem) {
            let playing = viewerController?.isSlideshowPlaying ?? false
            slideItem.title = playing ? "Pause Slideshow" : "Start Slideshow"
        }
    }

    // MARK: - Menu Bar

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu

        appMenu.addItem(withTitle: "About Minimalist Viewer", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings(_:)), keyEquivalent: ",")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Minimalist Viewer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // File menu
        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "File")
        fileMenuItem.submenu = fileMenu

        fileMenu.addItem(withTitle: "Open…", action: #selector(openDocument(_:)), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "Save Processed Image As…", action: #selector(saveProcessedImageMenu(_:)), keyEquivalent: "s")
        fileMenu.addItem(withTitle: "Reveal in Finder", action: #selector(revealInFinderMenu(_:)), keyEquivalent: "r")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Move to Trash", action: #selector(deleteImageMenu(_:)), keyEquivalent: "\u{08}")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        // Edit menu
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenuItem.submenu = editMenu

        editMenu.addItem(withTitle: "Undo Delete", action: #selector(undoDeleteMenu(_:)), keyEquivalent: "z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Copy Image", action: #selector(copyImageMenu(_:)), keyEquivalent: "c")

        // View menu
        let viewMenuItem = NSMenuItem()
        mainMenu.addItem(viewMenuItem)
        let viewMenu = NSMenu(title: "View")
        viewMenu.delegate = self
        viewMenuItem.submenu = viewMenu

        viewMenu.addItem(withTitle: "Toggle Full Screen", action: #selector(toggleFullScreenMenu(_:)), keyEquivalent: "f")
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Rotate 90° Clockwise", action: #selector(rotateCWMenu(_:)), keyEquivalent: "")
        viewMenu.addItem(withTitle: "Rotate 90° Counterclockwise", action: #selector(rotateCCWMenu(_:)), keyEquivalent: "")
        viewMenu.addItem(withTitle: "Flip Horizontal (Mirror)", action: #selector(flipHorizontalMenu(_:)), keyEquivalent: "")
        viewMenu.addItem(withTitle: "Flip Vertical", action: #selector(flipVerticalMenu(_:)), keyEquivalent: "")
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: "Next Image", action: #selector(nextImageMenu(_:)), keyEquivalent: "")
        viewMenu.addItem(withTitle: "Previous Image", action: #selector(previousImageMenu(_:)), keyEquivalent: "")
        viewMenu.addItem(withTitle: "First Image in Folder", action: #selector(firstImageMenu(_:)), keyEquivalent: "")
        viewMenu.addItem(withTitle: "Last Image in Folder", action: #selector(lastImageMenu(_:)), keyEquivalent: "")
        viewMenu.addItem(.separator())

        let slideItem = NSMenuItem(title: "Start Slideshow", action: #selector(toggleSlideshowMenu(_:)), keyEquivalent: "")
        viewMenu.addItem(slideItem)
        self.slideshowMenuItem = slideItem

        let sortMenuItem = NSMenuItem(title: "Sort Folder By", action: nil, keyEquivalent: "")
        let sortMenu = NSMenu(title: "Sort Folder By")
        sortMenu.delegate = self
        sortMenu.addItem(withTitle: "Shuffle (Random)", action: #selector(toggleShuffleMenu(_:)), keyEquivalent: "")
        sortMenu.addItem(.separator())
        for field in FolderSortField.allCases {
            let item = NSMenuItem(title: field.displayName, action: #selector(selectSortFieldMenu(_:)), keyEquivalent: "")
            item.representedObject = field.rawValue
            sortMenu.addItem(item)
        }
        sortMenu.addItem(.separator())
        let ascItem = NSMenuItem(title: "Ascending", action: #selector(selectSortDirectionMenu(_:)), keyEquivalent: "")
        ascItem.representedObject = true
        sortMenu.addItem(ascItem)
        let descItem = NSMenuItem(title: "Descending", action: #selector(selectSortDirectionMenu(_:)), keyEquivalent: "")
        descItem.representedObject = false
        sortMenu.addItem(descItem)
        sortMenuItem.submenu = sortMenu
        viewMenu.addItem(sortMenuItem)
        self.sortSubmenu = sortMenu

        NSApp.mainMenu = mainMenu
    }
}
