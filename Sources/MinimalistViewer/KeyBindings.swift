import AppKit
import Foundation
import Observation

public enum ViewerAction: String, CaseIterable, Identifiable, Codable, Sendable {
    case nextImage
    case nextImageAlt
    case previousImage
    case previousImageAlt
    case firstImage
    case lastImage
    case toggleSlideshow
    case toggleShuffle
    case deleteImage
    case deleteImageAlt
    case toggleFullScreen
    case resetFit
    case actualSize
    case zoomIn
    case zoomOut
    case rotateCW
    case rotateCCW
    case flipHorizontal
    case flipVertical
    case toggleUpscale
    case compareBaseline
    case cycleScalingFilter
    case cycleBackground
    case toggleHUD
    case quitOrClose

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .nextImage: return "Next Image"
        case .nextImageAlt: return "Next Image (Alt)"
        case .previousImage: return "Previous Image"
        case .previousImageAlt: return "Previous Image (Alt)"
        case .firstImage: return "First Image in Folder"
        case .lastImage: return "Last Image in Folder"
        case .toggleSlideshow: return "Play / Pause Slideshow"
        case .toggleShuffle: return "Toggle Shuffle (Random Order)"
        case .deleteImage: return "Delete / Move to Trash"
        case .deleteImageAlt: return "Delete / Move to Trash (Alt)"
        case .toggleFullScreen: return "Toggle Full Screen"
        case .resetFit: return "Fit to Screen"
        case .actualSize: return "Actual Size (1:1)"
        case .zoomIn: return "Zoom In"
        case .zoomOut: return "Zoom Out"
        case .rotateCW: return "Rotate 90° Clockwise"
        case .rotateCCW: return "Rotate 90° Counterclockwise"
        case .flipHorizontal: return "Flip Horizontal (Mirror)"
        case .flipVertical: return "Flip Vertical"
        case .toggleUpscale: return "Toggle Small-Image Upscaling"
        case .compareBaseline: return "A/B Compare Scaling (Baseline)"
        case .cycleScalingFilter: return "Cycle Upscaler / Downscaler"
        case .cycleBackground: return "Cycle Canvas Background"
        case .toggleHUD: return "Pin / Unpin Floating HUD"
        case .quitOrClose: return "Quit / Close Viewer"
        }
    }

    public var defaultBinding: KeyBinding {
        switch self {
        case .nextImage: return KeyBinding(keyCode: 124, modifiers: []) // Right Arrow
        case .nextImageAlt: return KeyBinding(keyCode: 49, modifiers: []) // Space
        case .previousImage: return KeyBinding(keyCode: 123, modifiers: []) // Left Arrow
        case .previousImageAlt: return KeyBinding(keyCode: 49, modifiers: [.shift]) // Shift+Space
        case .firstImage: return KeyBinding(keyCode: 115, modifiers: []) // Home
        case .lastImage: return KeyBinding(keyCode: 119, modifiers: []) // End
        case .toggleSlideshow: return KeyBinding(keyCode: 35, modifiers: []) // P
        case .toggleShuffle: return KeyBinding(keyCode: 7, modifiers: []) // X
        case .deleteImage: return KeyBinding(keyCode: 117, modifiers: []) // Forward Delete (DEL)
        case .deleteImageAlt: return KeyBinding(keyCode: 51, modifiers: []) // Backspace (⌫)
        case .toggleFullScreen: return KeyBinding(keyCode: 3, modifiers: []) // F
        case .resetFit: return KeyBinding(keyCode: 29, modifiers: []) // 0
        case .actualSize: return KeyBinding(keyCode: 18, modifiers: []) // 1
        case .zoomIn: return KeyBinding(keyCode: 24, modifiers: []) // = / +
        case .zoomOut: return KeyBinding(keyCode: 27, modifiers: []) // -
        case .rotateCW: return KeyBinding(keyCode: 15, modifiers: []) // R
        case .rotateCCW: return KeyBinding(keyCode: 15, modifiers: [.shift]) // Shift+R
        case .flipHorizontal: return KeyBinding(keyCode: 4, modifiers: []) // H
        case .flipVertical: return KeyBinding(keyCode: 9, modifiers: []) // V
        case .toggleUpscale: return KeyBinding(keyCode: 32, modifiers: []) // U
        case .compareBaseline: return KeyBinding(keyCode: 8, modifiers: []) // C
        case .cycleScalingFilter: return KeyBinding(keyCode: 1, modifiers: []) // S
        case .cycleBackground: return KeyBinding(keyCode: 11, modifiers: []) // B
        case .toggleHUD: return KeyBinding(keyCode: 34, modifiers: []) // I
        case .quitOrClose: return KeyBinding(keyCode: 53, modifiers: []) // ESC
        }
    }
}

public struct KeyBinding: Codable, Equatable, Hashable, Sendable {
    public let keyCode: UInt16
    public let modifiersRaw: UInt

    public static let relevantModifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

    public init(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        self.keyCode = keyCode
        self.modifiersRaw = modifiers.intersection(Self.relevantModifiers).rawValue
    }

    public init(event: NSEvent) {
        self.init(keyCode: event.keyCode, modifiers: event.modifierFlags)
    }

    public var modifiers: NSEvent.ModifierFlags {
        NSEvent.ModifierFlags(rawValue: modifiersRaw).intersection(Self.relevantModifiers)
    }

    public func matches(_ event: NSEvent) -> Bool {
        let eventMods = event.modifierFlags.intersection(Self.relevantModifiers)
        return event.keyCode == keyCode && eventMods == modifiers
    }

    public var displayString: String {
        var parts = ""
        let mods = modifiers
        if mods.contains(.control) { parts += "⌃" }
        if mods.contains(.option) { parts += "⌥" }
        if mods.contains(.shift) { parts += "⇧" }
        if mods.contains(.command) { parts += "⌘" }
        parts += Self.keyName(for: keyCode)
        return parts
    }

    public static func keyName(for keyCode: UInt16) -> String {
        switch keyCode {
        case 0: return "A"
        case 1: return "S"
        case 2: return "D"
        case 3: return "F"
        case 4: return "H"
        case 5: return "G"
        case 6: return "Z"
        case 7: return "X"
        case 8: return "C"
        case 9: return "V"
        case 11: return "B"
        case 12: return "Q"
        case 13: return "W"
        case 14: return "E"
        case 15: return "R"
        case 16: return "Y"
        case 17: return "T"
        case 18: return "1"
        case 19: return "2"
        case 20: return "3"
        case 21: return "4"
        case 22: return "6"
        case 23: return "5"
        case 24: return "+"
        case 25: return "9"
        case 26: return "7"
        case 27: return "-"
        case 28: return "8"
        case 29: return "0"
        case 30: return "]"
        case 31: return "O"
        case 32: return "U"
        case 33: return "["
        case 34: return "I"
        case 35: return "P"
        case 36: return "Return"
        case 37: return "L"
        case 38: return "J"
        case 39: return "'"
        case 40: return "K"
        case 41: return ";"
        case 42: return "\\"
        case 43: return ","
        case 44: return "/"
        case 45: return "N"
        case 46: return "M"
        case 47: return "."
        case 48: return "Tab"
        case 49: return "Space"
        case 50: return "`"
        case 51: return "⌫"
        case 53: return "Esc"
        case 76: return "Enter"
        case 96: return "F5"
        case 97: return "F6"
        case 98: return "F7"
        case 99: return "F3"
        case 100: return "F8"
        case 101: return "F9"
        case 103: return "F11"
        case 109: return "F10"
        case 111: return "F12"
        case 115: return "Home"
        case 116: return "PgUp"
        case 117: return "⌦"
        case 118: return "F4"
        case 119: return "End"
        case 120: return "F2"
        case 121: return "PgDn"
        case 122: return "F1"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default: return "Key \(keyCode)"
        }
    }
}

@MainActor
@Observable
public final class KeyBindingStore {
    public static let shared = KeyBindingStore()

    private let defaults = UserDefaults.standard
    private let storageKey = "customKeyBindingsV1"

    public private(set) var bindings: [ViewerAction: KeyBinding] = [:]

    private init() {
        load()
    }

    public func binding(for action: ViewerAction) -> KeyBinding {
        bindings[action] ?? action.defaultBinding
    }

    public func setBinding(_ newBinding: KeyBinding, for action: ViewerAction) {
        bindings[action] = newBinding
        save()
    }

    public func resetBinding(for action: ViewerAction) {
        bindings[action] = action.defaultBinding
        save()
    }

    public func resetAllToDefaults() {
        var reset: [ViewerAction: KeyBinding] = [:]
        for action in ViewerAction.allCases {
            reset[action] = action.defaultBinding
        }
        bindings = reset
        defaults.removeObject(forKey: storageKey)
    }

    public func action(for event: NSEvent) -> ViewerAction? {
        for action in ViewerAction.allCases {
            if binding(for: action).matches(event) {
                return action
            }
        }
        // Convenience: allow Shift+= (+) for Zoom In if Zoom In is bound to default `=` (keyCode 24)
        let zoomInBinding = binding(for: .zoomIn)
        if zoomInBinding.keyCode == 24 && zoomInBinding.modifiers.isEmpty,
           event.keyCode == 24 && event.modifierFlags.intersection(KeyBinding.relevantModifiers) == [.shift] {
            return .zoomIn
        }
        return nil
    }

    public func conflictingAction(for binding: KeyBinding, excluding action: ViewerAction) -> ViewerAction? {
        for candidate in ViewerAction.allCases where candidate != action {
            if self.binding(for: candidate) == binding {
                return candidate
            }
        }
        return nil
    }

    private func load() {
        var loaded: [ViewerAction: KeyBinding] = [:]
        for action in ViewerAction.allCases {
            loaded[action] = action.defaultBinding
        }

        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([String: KeyBinding].self, from: data) {
            for (key, value) in decoded {
                if let action = ViewerAction(rawValue: key) {
                    loaded[action] = value
                }
            }
        }
        self.bindings = loaded
    }

    private func save() {
        var rawDict: [String: KeyBinding] = [:]
        for (action, binding) in bindings {
            rawDict[action.rawValue] = binding
        }
        if let data = try? JSONEncoder().encode(rawDict) {
            defaults.set(data, forKey: storageKey)
        }
    }
}
