import AppKit
import SwiftUI
import Observation

@MainActor
public final class ViewerWindow: NSWindow {
    public var onKeyDownEvent: ((NSEvent) -> Bool)?

    public override var canBecomeKey: Bool { true }
    public override var canBecomeMain: Bool { true }

    public override func keyDown(with event: NSEvent) {
        if let handler = onKeyDownEvent, handler(event) {
            return
        }
        super.keyDown(with: event)
    }

    public override func cancelOperation(_ sender: Any?) {
        if AppSettings.shared.escQuitsApp {
            NSApp.terminate(nil)
        } else {
            close()
        }
    }
}

@MainActor
public final class ViewerWindowController: NSWindowController, NSWindowDelegate {
    private struct DeletedRecord {
        let originalURL: URL
        let trashedURL: URL
        let originalIndex: Int
    }

    private let metalView: MetalImageView
    private let hudHostingView: NSHostingView<FloatingHUDPillView>
    private let centerHostingView: NSHostingView<CenterStatusOverlayView>
    private let toastHostingView: NSHostingView<ToastOverlayView>
    private let hudState = ViewerHUDState()
    private let settings = AppSettings.shared

    private var folderURLs: [URL] = []
    private var currentIndex: Int = 0
    private var currentImageURL: URL?
    private var isLocalVolume: Bool = true
    private var deletedHistory: [DeletedRecord] = []
    private var currentLoadTask: Task<Void, Never>?
    private var folderListTask: Task<Void, Never>?
    private var slowLoadingTimer: Task<Void, Never>?
    private var hudHideTask: Task<Void, Never>?
    private var toastHideTask: Task<Void, Never>?
    private var hudPinnedVisible: Bool = false

    private var isInstantFullScreen: Bool = false
    private var savedWindowedFrame: NSRect?
    private var lastObservedNeuralPreset: NeuralModelPreset = AppSettings.shared.neuralModelPreset
    private var lastObservedInstalledPresets: Set<NeuralModelPreset> = CoreMLModelManager.shared.installedPresets

    public var onOpenFileRequested: (() -> Void)?
    public var onOpenSettingsRequested: (() -> Void)?

    public init() {
        let initialFrame = Self.defaultWindowedFrame()
        let window = ViewerWindow(
            contentRect: initialFrame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Minimalist Viewer"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.backgroundColor = NSColor(red: 0.015, green: 0.015, blue: 0.018, alpha: 1.0)
        window.appearance = NSAppearance(named: .darkAqua)
        window.collectionBehavior = [.fullScreenAuxiliary, .managed]

        let metal = MetalImageView(frame: window.contentView?.bounds ?? initialFrame)
        metal.autoresizingMask = [.width, .height]
        metal.upscaleSmallImages = settings.upscaleSmallImages
        metal.upscaleFilter = settings.upscaleFilter
        metal.downscaleFilter = settings.downscaleFilter
        metal.neuralStrength = Float(settings.neuralStrength)
        self.metalView = metal

        // Placeholder hosting views; closures wired after super.init
        let placeholderHUD = FloatingHUDPillView(
            state: hudState,
            settings: settings,
            onPrevious: {},
            onNext: {},
            onToggleActualSize: {},
            onToggleFullScreen: {},
            onOpenSettings: {}
        )
        let hudHosting = ConditionalHitHostingView(rootView: placeholderHUD)
        hudHosting.translatesAutoresizingMaskIntoConstraints = false
        self.hudHostingView = hudHosting

        let placeholderCenter = CenterStatusOverlayView(
            state: hudState,
            onOpenFile: {},
            onOpenSettings: {}
        )
        let centerHosting = ConditionalHitHostingView(rootView: placeholderCenter)
        centerHosting.translatesAutoresizingMaskIntoConstraints = false
        self.centerHostingView = centerHosting

        let toastHosting = ConditionalHitHostingView(rootView: ToastOverlayView(state: hudState))
        toastHosting.translatesAutoresizingMaskIntoConstraints = false
        toastHosting.shouldAcceptHits = { false }
        self.toastHostingView = toastHosting

        super.init(window: window)
        window.delegate = self

        let container = NSView(frame: window.contentView?.bounds ?? initialFrame)
        container.autoresizingMask = [.width, .height]
        container.addSubview(metal)
        container.addSubview(centerHosting)
        container.addSubview(hudHosting)
        container.addSubview(toastHosting)
        window.contentView = container

        NSLayoutConstraint.activate([
            hudHosting.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            hudHosting.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -10),
            centerHosting.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            centerHosting.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            toastHosting.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            toastHosting.topAnchor.constraint(equalTo: container.topAnchor, constant: 18)
        ])

        hudHosting.shouldAcceptHits = { [weak self] in
            guard let self else { return false }
            return self.hudState.hasImage && self.hudState.isVisible
        }
        centerHosting.shouldAcceptHits = { [weak self] in
            guard let self else { return false }
            return !self.hudState.hasImage || self.hudState.errorMessage != nil || self.hudState.isLoadingSlow
        }

        // Wire HUD callbacks
        hudHosting.rootView = FloatingHUDPillView(
            state: hudState,
            settings: settings,
            onPrevious: { [weak self] in self?.showPreviousImage() },
            onNext: { [weak self] in self?.showNextImage() },
            onToggleActualSize: { [weak self] in
                guard let self else { return }
                let center = NSPoint(x: self.metalView.bounds.midX, y: self.metalView.bounds.midY)
                self.metalView.toggleActualSize(anchoredAt: center)
            },
            onToggleFullScreen: { [weak self] in self?.toggleInstantFullScreen() },
            onOpenSettings: { [weak self] in self?.onOpenSettingsRequested?() }
        )

        centerHosting.rootView = CenterStatusOverlayView(
            state: hudState,
            onOpenFile: { [weak self] in self?.onOpenFileRequested?() },
            onOpenSettings: { [weak self] in self?.onOpenSettingsRequested?() }
        )

        // Wire Metal view callbacks
        metalView.onZoomChanged = { [weak self] scale in
            self?.hudState.zoomPercent = max(1, Int((scale * 100.0).rounded()))
        }
        metalView.onFileDropped = { [weak self] url in
            self?.open(url: url, launchMode: false)
        }
        metalView.onMouseMovedInView = { [weak self] pt in
            self?.handleMouseMoved(at: pt)
        }
        metalView.onNeuralEnhancingChanged = { [weak self] enhancing in
            self?.hudState.isNeuralEnhancing = enhancing
        }

        window.onKeyDownEvent = { [weak self] event in
            self?.handleKeyDown(event) ?? false
        }

        observeSettings()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Settings Observation

    private func observeSettings() {
        withObservationTracking {
            _ = settings.upscaleSmallImages
            _ = settings.upscaleFilter
            _ = settings.downscaleFilter
            _ = settings.neuralModelPreset
            _ = settings.neuralStrength
            _ = CoreMLModelManager.shared.installedPresets
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let presetChanged = self.lastObservedNeuralPreset != self.settings.neuralModelPreset
                let installedChanged = self.lastObservedInstalledPresets != CoreMLModelManager.shared.installedPresets
                self.lastObservedNeuralPreset = self.settings.neuralModelPreset
                self.lastObservedInstalledPresets = CoreMLModelManager.shared.installedPresets

                self.metalView.upscaleSmallImages = self.settings.upscaleSmallImages
                self.metalView.upscaleFilter = self.settings.upscaleFilter
                self.metalView.downscaleFilter = self.settings.downscaleFilter
                self.metalView.neuralStrength = Float(self.settings.neuralStrength)
                if (presetChanged || installedChanged) && self.settings.upscaleFilter == .neuralEngine && CoreMLModelManager.shared.activeModelURL != nil {
                    self.metalView.refreshNeuralUpscaleIfNeeded()
                }
                self.observeSettings()
            }
        }
    }

    // MARK: - Opening Images & Folder Navigation

    public func open(url: URL, launchMode: Bool) {
        let standardized = url.standardizedFileURL

        if launchMode && settings.openInFullScreen && !isInstantFullScreen {
            enterInstantFullScreen()
        } else if !isInstantFullScreen {
            showWindow(nil)
        }

        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeFirstResponder(metalView)

        loadImage(at: standardized)

        // Enumerate sibling images asynchronously so opening is never blocked
        folderListTask?.cancel()
        folderListTask = Task { [weak self] in
            let result = await ImageLoader.listSiblingImages(for: standardized)
            guard let self, !Task.isCancelled else { return }
            self.folderURLs = result.urls
            self.currentIndex = result.currentIndex
            self.isLocalVolume = result.isLocal
            self.hudState.currentIndex = result.currentIndex
            self.hudState.totalCount = result.urls.count
            self.triggerPrefetch()
        }
    }

    private func loadImage(at url: URL) {
        currentLoadTask?.cancel()
        slowLoadingTimer?.cancel()

        currentImageURL = url
        hudState.errorMessage = nil
        hudState.fileName = url.lastPathComponent
        window?.title = url.lastPathComponent

        // Only show a loading indicator if disk/network read takes longer than 250ms
        slowLoadingTimer = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            self.hudState.isLoadingSlow = true
        }

        currentLoadTask = Task { [weak self] in
            do {
                let loaded = try await ImageLoader.shared.load(url: url)
                guard let self, !Task.isCancelled else { return }
                self.slowLoadingTimer?.cancel()
                self.hudState.isLoadingSlow = false
                self.hudState.errorMessage = nil
                self.hudState.hasImage = true
                self.hudState.fileName = loaded.url.lastPathComponent
                self.hudState.resolutionText = "\(loaded.width)×\(loaded.height)"
                self.hudState.formatName = loaded.formatName
                self.metalView.display(image: loaded)
                self.triggerPrefetch()
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.slowLoadingTimer?.cancel()
                self.hudState.isLoadingSlow = false
                self.hudState.errorMessage = error.localizedDescription
            }
        }
    }

    public func showNextImage() {
        guard folderURLs.count > 1 else { return }
        if currentIndex + 1 < folderURLs.count {
            currentIndex += 1
        } else if settings.loopFolderNavigation {
            currentIndex = 0
        } else {
            return
        }
        hudState.currentIndex = currentIndex
        loadImage(at: folderURLs[currentIndex])
    }

    public func showPreviousImage() {
        guard folderURLs.count > 1 else { return }
        if currentIndex - 1 >= 0 {
            currentIndex -= 1
        } else if settings.loopFolderNavigation {
            currentIndex = folderURLs.count - 1
        } else {
            return
        }
        hudState.currentIndex = currentIndex
        loadImage(at: folderURLs[currentIndex])
    }

    public func showFirstImage() {
        guard !folderURLs.isEmpty, currentIndex != 0 else { return }
        currentIndex = 0
        hudState.currentIndex = currentIndex
        loadImage(at: folderURLs[currentIndex])
    }

    public func showLastImage() {
        guard !folderURLs.isEmpty else { return }
        let lastIdx = folderURLs.count - 1
        guard currentIndex != lastIdx else { return }
        currentIndex = lastIdx
        hudState.currentIndex = currentIndex
        loadImage(at: folderURLs[currentIndex])
    }

    private func triggerPrefetch() {
        guard folderURLs.count > 1 else { return }
        var toPrefetch: [URL] = []

        func indexWrapped(_ i: Int) -> Int? {
            if i >= 0 && i < folderURLs.count { return i }
            guard settings.loopFolderNavigation else { return nil }
            return (i % folderURLs.count + folderURLs.count) % folderURLs.count
        }

        if isLocalVolume {
            // Local SSD: prefetch 2 ahead + 1 behind for instant zero-latency stepping
            for offset in [1, -1, 2] {
                if let idx = indexWrapped(currentIndex + offset), idx != currentIndex {
                    toPrefetch.append(folderURLs[idx])
                }
            }
        } else {
            // Remote share (SMB/NFS/WebDAV): gently prefetch only the next image
            if let nextIdx = indexWrapped(currentIndex + 1), nextIdx != currentIndex {
                toPrefetch.append(folderURLs[nextIdx])
            }
        }

        Task {
            await ImageLoader.shared.prefetch(urls: toPrefetch)
        }
    }

    // MARK: - Delete (Trash / Network Fallback) & Undo

    public var canUndoDelete: Bool { !deletedHistory.isEmpty }

    public func deleteCurrentImage() {
        guard let url = currentImageURL, hudState.hasImage else { return }

        if settings.confirmBeforeDelete {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Move “\(url.lastPathComponent)” to Trash?"
            alert.informativeText = isLocalVolume
                ? "You can undo this with ⌘Z."
                : "This file is on a network or external volume. If Trash is unavailable on this share, you will be asked before permanent deletion."
            alert.addButton(withTitle: "Move to Trash")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() != .alertFirstButtonReturn {
                return
            }
        }

        performTrashOrFallback(for: url)
    }

    private func performTrashOrFallback(for url: URL) {
        let deletedIdx = folderURLs.firstIndex(of: url) ?? currentIndex

        Task { [weak self] in
            let outcome: Result<URL?, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    var resultingURL: NSURL?
                    try FileManager.default.trashItem(at: url, resultingItemURL: &resultingURL)
                    return .success(resultingURL as URL?)
                } catch {
                    return .failure(error)
                }
            }.value

            guard let self else { return }

            switch outcome {
            case .success(let trashedURL):
                await ImageLoader.shared.evict(url: url)
                if let trashedURL {
                    self.deletedHistory.append(
                        DeletedRecord(originalURL: url, trashedURL: trashedURL, originalIndex: deletedIdx)
                    )
                    self.showToast("Moved \(url.lastPathComponent) to Trash • ⌘Z to Undo")
                } else {
                    self.showToast("Moved \(url.lastPathComponent) to Trash")
                }
                self.advanceAfterRemoving(url: url, removedIndex: deletedIdx)

            case .failure(let error):
                let nsError = error as NSError
                let isTrashUnsupported =
                    (nsError.domain == NSCocoaErrorDomain && nsError.code == NSFeatureUnsupportedError) ||
                    !self.isLocalVolume

                if isTrashUnsupported {
                    if self.settings.allowImmediatePermanentDelete {
                        self.performPermanentDelete(for: url, deletedIndex: deletedIdx)
                    } else {
                        self.promptPermanentDelete(for: url, deletedIndex: deletedIdx, reason: error.localizedDescription)
                    }
                } else {
                    self.showToast("Delete failed: \(error.localizedDescription)", isWarning: true)
                }
            }
        }
    }

    private func promptPermanentDelete(for url: URL, deletedIndex: Int, reason: String) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Trash is not available on this volume"
        alert.informativeText = "Permanently delete “\(url.lastPathComponent)”? This cannot be undone."
        alert.addButton(withTitle: "Delete Permanently")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn else { return }
        performPermanentDelete(for: url, deletedIndex: deletedIndex)
    }

    private func performPermanentDelete(for url: URL, deletedIndex: Int) {
        Task { [weak self] in
            let deleteError: Error? = await Task.detached(priority: .userInitiated) {
                do {
                    try FileManager.default.removeItem(at: url)
                    return nil
                } catch {
                    return error
                }
            }.value

            guard let self else { return }
            if let deleteError {
                self.showToast("Permanent delete failed: \(deleteError.localizedDescription)", isWarning: true)
            } else {
                await ImageLoader.shared.evict(url: url)
                self.showToast("Permanently deleted \(url.lastPathComponent)", isWarning: true)
                self.advanceAfterRemoving(url: url, removedIndex: deletedIndex)
            }
        }
    }

    private func advanceAfterRemoving(url: URL, removedIndex: Int) {
        if let idx = folderURLs.firstIndex(of: url) {
            folderURLs.remove(at: idx)
        }
        hudState.totalCount = folderURLs.count

        if folderURLs.isEmpty {
            currentImageURL = nil
            currentIndex = 0
            hudState.currentIndex = 0
            hudState.hasImage = false
            hudState.fileName = ""
            hudState.resolutionText = ""
            hudState.formatName = ""
            metalView.clearImage()
            return
        }

        let nextIndex = min(removedIndex, folderURLs.count - 1)
        currentIndex = nextIndex
        hudState.currentIndex = nextIndex
        loadImage(at: folderURLs[nextIndex])
    }

    public func undoLastDelete() {
        guard let record = deletedHistory.popLast() else {
            showToast("Nothing to undo")
            return
        }

        Task { [weak self] in
            let restoreError: Error? = await Task.detached(priority: .userInitiated) {
                do {
                    try FileManager.default.moveItem(at: record.trashedURL, to: record.originalURL)
                    return nil
                } catch {
                    return error
                }
            }.value

            guard let self else { return }
            if let restoreError {
                self.showToast("Undo failed: \(restoreError.localizedDescription)")
                return
            }

            let insertIdx = min(record.originalIndex, self.folderURLs.count)
            if !self.folderURLs.contains(record.originalURL) {
                self.folderURLs.insert(record.originalURL, at: insertIdx)
            }
            let restoredIdx = self.folderURLs.firstIndex(of: record.originalURL) ?? insertIdx
            self.currentIndex = restoredIdx
            self.hudState.currentIndex = restoredIdx
            self.hudState.totalCount = self.folderURLs.count
            self.loadImage(at: record.originalURL)
            self.showToast("Restored \(record.originalURL.lastPathComponent)")
        }
    }

    private func showToast(_ message: String, isWarning: Bool = false) {
        toastHideTask?.cancel()
        hudState.toastIsWarning = isWarning
        hudState.toastMessage = message
        toastHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.8))
            guard let self, !Task.isCancelled else { return }
            self.hudState.toastMessage = nil
        }
    }

    // MARK: - Instant Borderless Full-Screen

    public func toggleInstantFullScreen() {
        if isInstantFullScreen {
            exitInstantFullScreen()
        } else {
            enterInstantFullScreen()
        }
    }

    public func enterInstantFullScreen() {
        guard let window else { return }
        if !isInstantFullScreen {
            savedWindowedFrame = window.frame
        }
        let targetScreen = Self.screenContainingMouse() ?? window.screen ?? NSScreen.main
        guard let screenFrame = targetScreen?.frame else { return }

        isInstantFullScreen = true
        hudState.isFullScreen = true

        window.styleMask = [.borderless]
        window.level = .normal
        window.setFrame(screenFrame, display: true)
        NSApp.presentationOptions = [.autoHideMenuBar, .autoHideDock]
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(metalView)
    }

    public func exitInstantFullScreen() {
        guard let window, isInstantFullScreen else { return }
        isInstantFullScreen = false
        hudState.isFullScreen = false

        NSApp.presentationOptions = []
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.level = .normal

        let frame = savedWindowedFrame ?? Self.defaultWindowedFrame()
        window.setFrame(frame, display: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(metalView)
    }

    // MARK: - Keyboard Handling

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        guard let action = KeyBindingStore.shared.action(for: event) else {
            return false
        }

        switch action {
        case .quitOrClose:
            if settings.escQuitsApp {
                NSApp.terminate(nil)
            } else {
                close()
            }
        case .nextImage, .nextImageAlt:
            showNextImage()
        case .previousImage, .previousImageAlt:
            showPreviousImage()
        case .firstImage:
            showFirstImage()
        case .lastImage:
            showLastImage()
        case .deleteImage, .deleteImageAlt:
            deleteCurrentImage()
        case .toggleFullScreen:
            toggleInstantFullScreen()
        case .resetFit:
            metalView.resetToDefaultFit()
        case .actualSize:
            metalView.setActualSize()
        case .zoomIn:
            metalView.zoomBy(factor: 1.25)
        case .zoomOut:
            metalView.zoomBy(factor: 0.8)
        case .rotateCW:
            rotateImage(quarterTurnsDelta: 1)
        case .rotateCCW:
            rotateImage(quarterTurnsDelta: -1)
        case .flipHorizontal:
            toggleFlipHorizontal()
        case .flipVertical:
            toggleFlipVertical()
        case .toggleUpscale:
            settings.upscaleSmallImages.toggle()
        case .compareBaseline:
            toggleBaselineCompare()
        case .cycleScalingFilter:
            cycleScalingFilter()
        case .toggleHUD:
            hudPinnedVisible.toggle()
            hudState.isVisible = hudPinnedVisible
            if !hudPinnedVisible {
                scheduleHUDHide()
            }
        }
        return true
    }

    public func rotateImage(quarterTurnsDelta: Int) {
        guard hudState.hasImage else { return }
        metalView.rotate(quarterTurnsDelta: quarterTurnsDelta)
        let degrees = metalView.rotationQuarterTurns * 90
        if degrees == 0 {
            showToast("Rotation Reset (0°)")
        } else {
            showToast("Rotated \(degrees)°")
        }
    }

    public func toggleFlipHorizontal() {
        guard hudState.hasImage else { return }
        metalView.toggleFlipHorizontal()
        showToast(metalView.isFlippedHorizontal ? "Mirrored (Horizontal Flip)" : "Horizontal Flip Reset")
    }

    public func toggleFlipVertical() {
        guard hudState.hasImage else { return }
        metalView.toggleFlipVertical()
        showToast(metalView.isFlippedVertical ? "Flipped Vertically" : "Vertical Flip Reset")
    }

    public func copyCurrentImageToClipboard() {
        guard let url = currentImageURL, hudState.hasImage else { return }
        let fileName = url.lastPathComponent

        Task { [weak self] in
            let copied: Bool = await Task.detached(priority: .userInitiated) {
                let image = NSImage(contentsOf: url)
                return await MainActor.run {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    var items: [NSPasteboardWriting] = [url as NSURL]
                    if let image {
                        items.append(image)
                    }
                    return pb.writeObjects(items)
                }
            }.value

            guard let self else { return }
            if copied {
                self.showToast("Copied \(fileName) to Clipboard")
            } else {
                self.showToast("Failed to copy \(fileName)", isWarning: true)
            }
        }
    }

    public func revealCurrentImageInFinder() {
        guard let url = currentImageURL, hudState.hasImage else { return }
        if isInstantFullScreen {
            NSApp.presentationOptions = []
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private var activeUpscalerDisplayLabel: String {
        if settings.upscaleFilter == .neuralEngine {
            let preset = settings.neuralModelPreset
            let modelName = preset == .custom ? CoreMLModelManager.shared.customModelName : preset.shortName
            let pct = Int((settings.neuralStrength * 100).rounded())
            return "Neural (\(modelName), \(pct)%)"
        }
        return settings.upscaleFilter.shortName
    }

    private func toggleBaselineCompare() {
        guard hudState.hasImage else { return }
        if abs(metalView.scale - 1.0) <= 0.001 {
            showToast("1:1 Actual Size — no scaling active")
            return
        }

        metalView.isComparingBaseline.toggle()
        if metalView.scale < 0.999 {
            if metalView.isComparingBaseline {
                showToast("Compare: Hardware Mipmaps (Baseline)")
            } else {
                showToast("Active: \(settings.downscaleFilter.shortName)")
            }
        } else {
            if metalView.isComparingBaseline {
                showToast("Compare: Lanczos-3 (Baseline)")
            } else {
                showToast("Active: \(activeUpscalerDisplayLabel)")
            }
        }
    }

    private func cycleScalingFilter() {
        guard hudState.hasImage else { return }
        metalView.isComparingBaseline = false

        if metalView.scale < 0.999 {
            let all = DownscaleFilter.allCases
            if let idx = all.firstIndex(of: settings.downscaleFilter) {
                settings.downscaleFilter = all[(idx + 1) % all.count]
            }
            showToast("Downscaler: \(settings.downscaleFilter.shortName)")
        } else {
            let all = UpscaleFilter.allCases
            if let idx = all.firstIndex(of: settings.upscaleFilter) {
                settings.upscaleFilter = all[(idx + 1) % all.count]
            }
            showToast("Upscaler: \(activeUpscalerDisplayLabel)")
        }
    }

    // MARK: - Auto-Hiding HUD

    private func handleMouseMoved(at point: NSPoint) {
        guard settings.showHUDOnHover, hudState.hasImage else { return }
        // Show HUD when cursor moves into the bottom 130pt zone
        if point.y < 130 || hudPinnedVisible {
            if !hudState.isVisible {
                hudState.isVisible = true
            }
            scheduleHUDHide()
        }
    }

    private func scheduleHUDHide() {
        hudHideTask?.cancel()
        guard !hudPinnedVisible else { return }
        hudHideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard let self, !Task.isCancelled else { return }
            if !self.hudState.isHoveringHUD && !self.hudPinnedVisible {
                self.hudState.isVisible = false
            } else {
                self.scheduleHUDHide()
            }
        }
    }

    // MARK: - Helpers

    public func windowWillClose(_ notification: Notification) {
        NSApp.presentationOptions = []
    }

    private static func screenContainingMouse() -> NSScreen? {
        let loc = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(loc, $0.frame, false) }
    }

    private static func defaultWindowedFrame() -> NSRect {
        let screen = screenContainingMouse() ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let w = min(1200, visible.width * 0.78)
        let h = min(820, visible.height * 0.78)
        return NSRect(
            x: visible.midX - w * 0.5,
            y: visible.midY - h * 0.5,
            width: w,
            height: h
        )
    }
}

/// NSHostingView subclass that only captures hits when its overlay is actually visible.
@MainActor
private final class ConditionalHitHostingView<Content: View>: NSHostingView<Content> {
    var shouldAcceptHits: (() -> Bool)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard shouldAcceptHits?() ?? true else { return nil }
        return super.hitTest(point)
    }
}
