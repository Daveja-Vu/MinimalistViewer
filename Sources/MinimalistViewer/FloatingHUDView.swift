import SwiftUI
import Observation

@MainActor
@Observable
public final class ViewerHUDState {
    public var fileName: String = ""
    public var resolutionText: String = ""
    public var formatName: String = ""
    public var isHDR: Bool = false
    public var zoomPercent: Int = 100
    public var currentIndex: Int = 0
    public var totalCount: Int = 0
    public var isFullScreen: Bool = false
    public var isSlideshowPlaying: Bool = false
    public var isVisible: Bool = false
    public var isLoadingSlow: Bool = false
    public var errorMessage: String? = nil
    public var toastMessage: String? = nil
    public var toastIsWarning: Bool = false
    public var isNeuralEnhancing: Bool = false
    public var hasImage: Bool = false
    public var isHoveringHUD: Bool = false
}

/// Compact bottom floating pill (sized to its intrinsic content so the rest of the canvas receives all input).
public struct FloatingHUDPillView: View {
    @Bindable var state: ViewerHUDState
    @Bindable var settings: AppSettings

    let onPrevious: () -> Void
    let onNext: () -> Void
    let onToggleSlideshow: () -> Void
    let onToggleActualSize: () -> Void
    let onToggleFullScreen: () -> Void
    let onOpenSettings: () -> Void

    public var body: some View {
        HStack(spacing: 12) {
            if state.totalCount > 1 {
                HStack(spacing: 4) {
                    HUDIconButton(systemName: "chevron.left", help: "Previous (←)", action: onPrevious)
                    Text("\(state.currentIndex + 1)/\(state.totalCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 36)
                    HUDIconButton(systemName: "chevron.right", help: "Next (→ / Space)", action: onNext)
                    HUDIconButton(
                        systemName: state.isSlideshowPlaying ? "pause.fill" : "play.fill",
                        isActive: state.isSlideshowPlaying,
                        help: state.isSlideshowPlaying ? "Pause Slideshow (P)" : "Start Slideshow (P)",
                        action: onToggleSlideshow
                    )
                }

                Divider()
                    .frame(height: 16)
                    .opacity(0.35)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(state.fileName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 260, alignment: .leading)
                HStack(spacing: 4) {
                    Text("\(state.resolutionText) • \(state.formatName)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if state.isHDR {
                        Text("HDR")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(settings.enableHDR ? Color.orange : Color.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(
                                Capsule()
                                    .fill((settings.enableHDR ? Color.orange : Color.secondary).opacity(0.18))
                            )
                    }
                }
            }

            Divider()
                .frame(height: 16)
                .opacity(0.35)

            Button(action: onToggleActualSize) {
                Text("\(state.zoomPercent)%")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .frame(minWidth: 42)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                    )
            }
            .buttonStyle(.plain)
            .help("Toggle Actual Size 1:1 (Click or 1)")

            if state.totalCount > 1 {
                Menu {
                    Button {
                        settings.shuffleFolderOrder.toggle()
                    } label: {
                        if settings.shuffleFolderOrder {
                            Label("Shuffle (Random)", systemImage: "checkmark")
                        } else {
                            Text("Shuffle (Random)")
                        }
                    }
                    Divider()
                    ForEach(FolderSortField.allCases) { field in
                        Button {
                            settings.shuffleFolderOrder = false
                            settings.folderSortField = field
                        } label: {
                            if !settings.shuffleFolderOrder && settings.folderSortField == field {
                                Label(field.displayName, systemImage: "checkmark")
                            } else {
                                Text(field.displayName)
                            }
                        }
                    }
                    Divider()
                    Button {
                        settings.shuffleFolderOrder = false
                        settings.folderSortAscending = true
                    } label: {
                        if !settings.shuffleFolderOrder && settings.folderSortAscending {
                            Label(settings.folderSortField.directionLabel(ascending: true), systemImage: "checkmark")
                        } else {
                            Text(settings.folderSortField.directionLabel(ascending: true))
                        }
                    }
                    Button {
                        settings.shuffleFolderOrder = false
                        settings.folderSortAscending = false
                    } label: {
                        if !settings.shuffleFolderOrder && !settings.folderSortAscending {
                            Label(settings.folderSortField.directionLabel(ascending: false), systemImage: "checkmark")
                        } else {
                            Text(settings.folderSortField.directionLabel(ascending: false))
                        }
                    }
                } label: {
                    let isCustomSort = settings.shuffleFolderOrder || settings.folderSortField != .name || !settings.folderSortAscending
                    Image(systemName: settings.shuffleFolderOrder ? "shuffle" : "arrow.up.arrow.down")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isCustomSort ? Color.accentColor : Color.primary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(settings.shuffleFolderOrder
                      ? "Shuffle: On (X)"
                      : "Sort Folder: \(settings.folderSortField.displayName) (\(settings.folderSortField.directionLabel(ascending: settings.folderSortAscending)))")
            }

            HUDIconButton(
                systemName: state.isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right.circle",
                help: state.isFullScreen ? "Exit Full Screen (F)" : "Enter Full Screen (F)",
                action: onToggleFullScreen
            )

            HUDIconButton(systemName: "gearshape", help: "Settings (⌘,)", action: onOpenSettings)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .modifier(GlassCapsuleModifier())
        .opacity(state.hasImage && state.isVisible ? 1.0 : 0.0)
        .offset(y: state.hasImage && state.isVisible ? 0 : 8)
        .animation(.easeOut(duration: 0.18), value: state.isVisible)
        .onHover { hovering in
            state.isHoveringHUD = hovering
        }
        .padding(16) // room for drop shadow
    }
}

/// Non-interactive top toast pill for brief feedback (e.g., Trash / Undo confirmation).
public struct ToastOverlayView: View {
    @Bindable var state: ViewerHUDState

    public var body: some View {
        Group {
            if let message = state.toastMessage {
                HStack(spacing: 8) {
                    Image(systemName: state.toastIsWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(state.toastIsWarning ? Color.orange : Color.secondary)
                    Text(message)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .modifier(GlassCapsuleModifier())
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if state.isNeuralEnhancing {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Enhancing…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .modifier(GlassCapsuleModifier())
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: state.toastMessage)
        .animation(.easeOut(duration: 0.18), value: state.isNeuralEnhancing)
        .padding(16)
    }
}

/// Compact center overlay for Empty State, Slow Loading, and Errors.
public struct CenterStatusOverlayView: View {
    @Bindable var state: ViewerHUDState
    let onOpenFile: () -> Void
    let onOpenSettings: () -> Void

    public var body: some View {
        Group {
            if let error = state.errorMessage {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text(error)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .modifier(GlassCapsuleModifier())
            } else if state.isLoadingSlow {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading…")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .modifier(GlassCapsuleModifier())
            } else if !state.hasImage {
                VStack(spacing: 16) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 48, weight: .ultraLight))
                        .foregroundStyle(.secondary)
                    Text("Minimalist Viewer")
                        .font(.title2.weight(.medium))
                        .foregroundStyle(.primary)
                    Text("Drop an image here or open a file to view")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        Button("Open Image…", action: onOpenFile)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)
                        Button("Settings", action: onOpenSettings)
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                    }
                    .padding(.top, 4)
                }
                .padding(36)
                .modifier(GlassCardModifier())
            }
        }
        .padding(24)
    }
}

private struct HUDIconButton: View {
    let systemName: String
    var isActive: Bool = false
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

private struct GlassCapsuleModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: .capsule)
                .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(.white.opacity(0.16), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        }
    }
}

private struct GlassCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: .rect(cornerRadius: 24))
                .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(.white.opacity(0.14), lineWidth: 0.75)
                )
                .shadow(color: .black.opacity(0.35), radius: 24, y: 12)
        }
    }
}
