import SwiftUI

public struct SettingsView: View {
    @Bindable var settings = AppSettings.shared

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
        .frame(width: 490, height: 590)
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
