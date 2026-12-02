import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct SettingsView: View {
    @Bindable var settings = AppSettings.shared
    @Bindable var modelManager = CoreMLModelManager.shared
    @Bindable var keyBindings = KeyBindingStore.shared

    public init() {}

    public var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }

            ShortcutsSettingsTab(keyBindings: keyBindings)
                .tabItem {
                    Label("Shortcuts", systemImage: "keyboard")
                }
        }
        .frame(width: 540, height: 610)
    }

    private var generalTab: some View {
        Form {
            Section("Window & Launch") {
                Toggle("Open files in instant full-screen (toolbars hidden)", isOn: $settings.openInFullScreen)
                Toggle("Press ESC to quit completely", isOn: $settings.escQuitsApp)
                Toggle("Show floating HUD on bottom hover", isOn: $settings.showHUDOnHover)
                Picker("Canvas Background", selection: $settings.canvasBackground) {
                    ForEach(CanvasBackground.allCases) { bg in
                        Text(bg.shortName).tag(bg)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Scaling & Hardware Acceleration") {
                Toggle("Display HDR / EDR highlights (iPhone HEIC, HDR AVIF/PNG)", isOn: $settings.enableHDR)
                Toggle("Upscale small images to fill screen", isOn: $settings.upscaleSmallImages)
                Picker("Upscaling Filter", selection: $settings.upscaleFilter) {
                    ForEach(UpscaleFilter.allCases) { filter in
                        Text(filter.shortName).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                Text(settings.upscaleFilter.filterDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if settings.upscaleFilter == .neuralEngine {
                    neuralModelControls
                }

                Divider()

                Picker("Downscaling Filter", selection: $settings.downscaleFilter) {
                    ForEach(DownscaleFilter.allCases) { filter in
                        Text(filter.shortName).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                Text(settings.downscaleFilter.filterDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("Navigation & File Actions") {
                Picker("Sort Folder By", selection: $settings.folderSortField) {
                    ForEach(FolderSortField.allCases) { field in
                        Text(field.displayName).tag(field)
                    }
                }
                .disabled(settings.shuffleFolderOrder)
                Picker("Sort Order", selection: $settings.folderSortAscending) {
                    Text(settings.folderSortField.directionLabel(ascending: true)).tag(true)
                    Text(settings.folderSortField.directionLabel(ascending: false)).tag(false)
                }
                .pickerStyle(.segmented)
                .disabled(settings.shuffleFolderOrder)
                Toggle("Shuffle folder order (Random, no repeats)", isOn: $settings.shuffleFolderOrder)
                HStack {
                    Text("Slideshow Interval")
                    Slider(value: $settings.slideshowInterval, in: 1.0...30.0, step: 1.0)
                    Text("\(Int(settings.slideshowInterval.rounded()))s")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 32, alignment: .trailing)
                }
                Toggle("Keep display awake during slideshow", isOn: $settings.keepAwakeDuringSlideshow)
                Toggle("Loop when reaching start/end of folder", isOn: $settings.loopFolderNavigation)
                Toggle("Ask for confirmation before deleting", isOn: $settings.confirmBeforeDelete)
                Toggle("Skip confirmation when Trash is unavailable", isOn: $settings.allowImmediatePermanentDelete)
                Label(
                    "Warning: When enabled, deleting files on network shares or volumes without Trash will permanently erase them immediately and cannot be undone.",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption)
                .foregroundStyle(settings.allowImmediatePermanentDelete ? .orange : .secondary)
                Toggle("Invert scroll-wheel zoom direction", isOn: $settings.invertScrollZoom)
                HStack {
                    Text("Scroll Zoom Sensitivity")
                    Slider(value: $settings.scrollZoomSensitivity, in: 0.3...2.5, step: 0.1)
                    Text(String(format: "%.1f×", settings.scrollZoomSensitivity))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var neuralModelControls: some View {
        let preset = settings.neuralModelPreset
        let isInstalled = modelManager.isInstalled(preset)

        VStack(alignment: .leading, spacing: 8) {
            Picker("Neural Model", selection: $settings.neuralModelPreset) {
                ForEach(NeuralModelPreset.allCases) { p in
                    Text(p.shortName).tag(p)
                }
            }
            .pickerStyle(.segmented)

            Text(preset.shortDescription)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if modelManager.isBusy {
                HStack(spacing: 10) {
                    ProgressView(value: modelManager.downloadProgress > 0 ? modelManager.downloadProgress : nil)
                        .progressViewStyle(.linear)
                    Button("Cancel") {
                        modelManager.cancelDownload()
                    }
                    .controlSize(.small)
                }
                Text(modelManager.statusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if isInstalled {
                HStack {
                    if preset == .natural2x {
                        Label("Built-in: 2xNomosUni SPAN (Ready offline)", systemImage: "checkmark.seal.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                    } else {
                        let labelName = preset == .custom ? modelManager.customModelName : preset.displayName
                        Label("Installed: \(labelName)", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                    }
                    Spacer()
                    if preset == .custom {
                        Button("Replace…") {
                            pickCustomModel()
                        }
                        .controlSize(.small)
                    }
                    if preset != .natural2x {
                        Button("Remove", role: .destructive) {
                            modelManager.removeModel(for: preset)
                        }
                        .controlSize(.small)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    if preset == .custom {
                        Button("Import Core ML Model…") {
                            pickCustomModel()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else {
                        Button("Download \(preset.displayName)") {
                            modelManager.download(preset: preset)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                Text("Saved in ~/Library/Application Support/MinimalistViewer/Models/.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if isInstalled {
                HStack {
                    Text("Neural Strength")
                        .font(.caption)
                    Slider(value: $settings.neuralStrength, in: 0.0...1.0, step: 0.05)
                    Text("\(Int((settings.neuralStrength * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 36, alignment: .trailing)
                }
                Text("Blends Neural Engine output with Lanczos-3 live on the GPU (40–65% keeps natural film grain and avoids an over-smoothed look).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let err = modelManager.errorText {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(.top, 4)
    }

    private func pickCustomModel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true // .mlpackage and .mlmodelc are directory bundles
        panel.allowsMultipleSelection = false
        panel.message = "Select a Core ML super-resolution model (.mlmodel, .mlpackage, or .mlmodelc)"
        panel.allowedContentTypes = [
            UTType(filenameExtension: "mlmodel"),
            UTType(filenameExtension: "mlpackage"),
            UTType(filenameExtension: "mlmodelc")
        ].compactMap { $0 }

        if panel.runModal() == .OK, let url = panel.url {
            modelManager.importCustomModel(from: url)
        }
    }
}

@MainActor
@Observable
private final class ShortcutRecorderController {
    var recordingAction: ViewerAction? = nil
    private var keyMonitor: Any? = nil

    func startRecording(for action: ViewerAction, store: KeyBindingStore) {
        stopRecording()
        recordingAction = action
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let captured = KeyBinding(event: event)
            store.setBinding(captured, for: action)
            self?.stopRecording()
            return nil
        }
    }

    func stopRecording() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        recordingAction = nil
    }
}

private struct ShortcutsSettingsTab: View {
    @Bindable var keyBindings: KeyBindingStore
    @Bindable var recorder = ShortcutRecorderController()

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ForEach(ViewerAction.allCases) { action in
                        shortcutRow(for: action)
                    }
                } header: {
                    Text("Keyboard Shortcuts — click any key to remap")
                }

                Section("Mouse, Trackpad & Menu") {
                    staticRow("Click Image", "Toggle Actual Size (1:1) / Fit")
                    staticRow("Scroll Wheel / Pinch", "Zoom at cursor")
                    staticRow("Click & Drag", "Pan image")
                    staticRow("⌘S", "Save processed/upscaled copy")
                    staticRow("⌘C", "Copy image to clipboard")
                    staticRow("⌘R", "Reveal image in Finder")
                    staticRow("⌘Z", "Undo last Trash delete")
                    staticRow("⌘O / ⌘,", "Open Image / Settings")
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                if recorder.recordingAction != nil {
                    Text("Press any key combination to bind…")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text("Changes save and apply immediately.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Reset All to Defaults") {
                    recorder.stopRecording()
                    keyBindings.resetAllToDefaults()
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .onDisappear {
            recorder.stopRecording()
        }
    }

    private func shortcutRow(for action: ViewerAction) -> some View {
        let current = keyBindings.binding(for: action)
        let isRecording = (recorder.recordingAction == action)
        let isModified = (current != action.defaultBinding)
        let conflict = keyBindings.conflictingAction(for: current, excluding: action)

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(action.label)
                if let conflict {
                    Text("Conflicts with \(conflict.label)")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            Spacer()

            if isModified && !isRecording {
                Button {
                    keyBindings.resetBinding(for: action)
                } label: {
                    Image(systemName: "arrow.uturn.backward.circle")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Reset to default (\(action.defaultBinding.displayString))")
            }

            Button {
                if isRecording {
                    recorder.stopRecording()
                } else {
                    recorder.startRecording(for: action, store: keyBindings)
                }
            } label: {
                Text(isRecording ? "Press key…" : current.displayString)
                    .font(.system(.caption, design: .rounded).weight(.semibold))
                    .frame(minWidth: 74)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isRecording ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(isRecording ? Color.accentColor : Color.primary.opacity(0.14), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
    }

    private func staticRow(_ keys: String, _ desc: String) -> some View {
        HStack {
            Text(desc)
                .foregroundStyle(.secondary)
            Spacer()
            Text(keys)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }
}
