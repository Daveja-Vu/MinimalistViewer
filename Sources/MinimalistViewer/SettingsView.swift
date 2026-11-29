import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct SettingsView: View {
    @Bindable var settings = AppSettings.shared
    @Bindable var modelManager = CoreMLModelManager.shared

    public init() {}

    public var body: some View {
        Form {
            Section("Window & Launch") {
                Toggle("Open files in instant full-screen (toolbars hidden)", isOn: $settings.openInFullScreen)
                Toggle("Press ESC to quit completely", isOn: $settings.escQuitsApp)
                Toggle("Show floating HUD on bottom hover", isOn: $settings.showHUDOnHover)
            }

            Section("Scaling & Hardware Acceleration") {
                Toggle("Upscale small images to fill screen", isOn: $settings.upscaleSmallImages)
                Picker("Metal Upscaling Filter", selection: $settings.upscaleFilter) {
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
            }

            Section("Navigation & File Actions") {
                Toggle("Loop when reaching start/end of folder", isOn: $settings.loopFolderNavigation)
                Toggle("Ask for confirmation before deleting (DEL)", isOn: $settings.confirmBeforeDelete)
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

            Section("Shortcuts") {
                VStack(alignment: .leading, spacing: 6) {
                    shortcutRow("Click Image", "Toggle Actual Size (1:1) / Fit")
                    shortcutRow("Scroll Wheel / Pinch", "Zoom at cursor")
                    shortcutRow("Click & Drag", "Pan image")
                    shortcutRow("← / → / Space", "Previous / Next image in folder")
                    shortcutRow("DEL / ⌫", "Move image to Trash")
                    shortcutRow("⌘Z", "Undo last Trash delete")
                    shortcutRow("F", "Toggle Full-Screen / Windowed")
                    shortcutRow("U", "Toggle Small-Image Upscaling")
                    shortcutRow("I", "Pin / Unpin Floating HUD")
                    shortcutRow("0 / 1 / + / -", "Fit / Actual Size / Zoom")
                    shortcutRow("ESC", "Quit Viewer")
                }
                .font(.caption)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 690)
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

    private func shortcutRow(_ keys: String, _ desc: String) -> some View {
        HStack {
            Text(keys)
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .frame(width: 140, alignment: .leading)
            Text(desc)
                .foregroundStyle(.secondary)
        }
    }
}
