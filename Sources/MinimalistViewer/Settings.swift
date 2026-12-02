import Foundation
import Observation

public enum UpscaleFilter: Int, CaseIterable, Identifiable, Sendable {
    case lanczos3 = 0
    case bicubic = 1
    case bilinear = 2
    case metalFX = 3
    case neuralEngine = 4

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .lanczos3: return "Lanczos-3 (Sharpest)"
        case .bicubic: return "Catmull-Rom Bicubic"
        case .bilinear: return "Hardware Bilinear"
        case .metalFX: return "MetalFX Spatial"
        case .neuralEngine: return "Neural Engine (Core ML)"
        }
    }

    public var shortName: String {
        switch self {
        case .lanczos3: return "Lanczos-3"
        case .bicubic: return "Bicubic"
        case .bilinear: return "Bilinear"
        case .metalFX: return "MetalFX"
        case .neuralEngine: return "Neural"
        }
    }

    public var filterDescription: String {
        switch self {
        case .lanczos3:
            return "Sharp 6×6 windowed-sinc shader in linear light. Best overall crispness for photos, with slight edge ringing on high-contrast lines."
        case .bicubic:
            return "Smooth 4×4 Catmull-Rom shader in linear light. Clean, natural upscaling with zero ringing."
        case .bilinear:
            return "Fastest hardware texture filtering. Softer edges with minimal GPU work."
        case .metalFX:
            return "Apple's edge-aware GPU spatial scaler (up to 4×, transitioning to Lanczos-3 at higher zoom). Great for diagonal edges and clean 1.5×–2× upscales."
        case .neuralEngine:
            return "AI super-resolution running asynchronously on the Apple Neural Engine (Core ML). Renders instantly with Lanczos-3, then swaps in the enhanced image."
        }
    }
}

public enum DownscaleFilter: Int, CaseIterable, Identifiable, Sendable {
    case lanczosMPS = 0
    case mipmaps = 1

    public var id: Int { rawValue }

    public var shortName: String {
        switch self {
        case .lanczosMPS: return "Lanczos (MPS)"
        case .mipmaps: return "Hardware Mipmaps"
        }
    }

    public var filterDescription: String {
        switch self {
        case .lanczosMPS:
            return "Apple Metal Performance Shaders Lanczos downscaling in 16-bit linear float. Crisper fine detail on high-res photos, especially on non-Retina displays."
        case .mipmaps:
            return "Hardware trilinear mipmap pyramid in linear light. Fastest continuous zoom with smooth anti-aliasing."
        }
    }
}

public enum CanvasBackground: String, CaseIterable, Identifiable, Sendable {
    case black = "black"
    case charcoal = "charcoal"
    case neutralGray = "neutralGray"
    case blurred = "blurred"

    public var id: String { rawValue }

    public var shortName: String {
        switch self {
        case .black: return "Black"
        case .charcoal: return "Charcoal"
        case .neutralGray: return "Gray"
        case .blurred: return "Blurred"
        }
    }

    public var displayName: String {
        switch self {
        case .black: return "Black"
        case .charcoal: return "Dark Charcoal"
        case .neutralGray: return "Neutral Gray"
        case .blurred: return "Ambient Blurred"
        }
    }

    /// Linear-light RGB values for Metal (matching sRGB #040405, #1C1C1E, #3A3A3C).
    public var linearRGB: SIMD3<Float> {
        switch self {
        case .black: return SIMD3<Float>(0.0012, 0.0012, 0.0015)
        case .charcoal: return SIMD3<Float>(0.0116, 0.0116, 0.0130)
        case .neutralGray: return SIMD3<Float>(0.0423, 0.0423, 0.0452)
        case .blurred: return SIMD3<Float>(0.006, 0.006, 0.008)
        }
    }
}

public enum FolderSortField: String, CaseIterable, Identifiable, Sendable {
    case name = "name"
    case dateModified = "dateModified"
    case dateCreated = "dateCreated"
    case fileSize = "fileSize"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .name: return "Name"
        case .dateModified: return "Date Modified"
        case .dateCreated: return "Date Created"
        case .fileSize: return "File Size"
        }
    }

    public func directionLabel(ascending: Bool) -> String {
        switch self {
        case .name: return ascending ? "A → Z" : "Z → A"
        case .dateModified, .dateCreated: return ascending ? "Oldest First" : "Newest First"
        case .fileSize: return ascending ? "Smallest First" : "Largest First"
        }
    }
}

public enum NeuralModelPreset: String, CaseIterable, Identifiable, Sendable {
    case natural2x = "natural2x"
    case fastX4v3 = "fast"
    case qualityX4Plus = "quality"
    case custom = "custom"

    public var id: String { rawValue }

    public var shortName: String {
        switch self {
        case .natural2x: return "Natural 2×"
        case .fastX4v3: return "Fast 4×"
        case .qualityX4Plus: return "Quality 4×"
        case .custom: return "Custom"
        }
    }

    public var displayName: String {
        switch self {
        case .natural2x: return "Natural 2× (Built-in)"
        case .fastX4v3: return "Fast 4× (x4v3 FP16)"
        case .qualityX4Plus: return "Quality 4× (x4plus)"
        case .custom: return "Custom Model"
        }
    }

    public var shortDescription: String {
        switch self {
        case .natural2x:
            return "Built-in 2xNomosUni SPAN (FP16, CC-BY-4.0). Fast, natural 2× photo upscaling that preserves realistic grain and bokeh."
        case .fastX4v3:
            return "Compact Real-ESRGAN x4v3 FP16 (~5–10× faster than x4plus; great for tiny images needing 4× enlargement)."
        case .qualityX4Plus:
            return "Full 23-block Real-ESRGAN x4plus RRDBNet (slower ~3–5s, maximum 4× detail reconstruction)."
        case .custom:
            return "Use any imported .mlmodel, .mlpackage, or .mlmodelc super-resolution model."
        }
    }
}

@MainActor
@Observable
public final class AppSettings {
    public static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    public var openInFullScreen: Bool {
        didSet { defaults.set(openInFullScreen, forKey: Keys.openInFullScreen) }
    }

    public var upscaleSmallImages: Bool {
        didSet { defaults.set(upscaleSmallImages, forKey: Keys.upscaleSmallImages) }
    }

    public var upscaleFilter: UpscaleFilter {
        didSet { defaults.set(upscaleFilter.rawValue, forKey: Keys.upscaleFilter) }
    }

    public var downscaleFilter: DownscaleFilter {
        didSet { defaults.set(downscaleFilter.rawValue, forKey: Keys.downscaleFilter) }
    }

    public var enableHDR: Bool {
        didSet { defaults.set(enableHDR, forKey: Keys.enableHDR) }
    }

    public var canvasBackground: CanvasBackground {
        didSet { defaults.set(canvasBackground.rawValue, forKey: Keys.canvasBackground) }
    }

    public var scrollZoomSensitivity: Double {
        didSet { defaults.set(scrollZoomSensitivity, forKey: Keys.scrollZoomSensitivity) }
    }

    public var invertScrollZoom: Bool {
        didSet { defaults.set(invertScrollZoom, forKey: Keys.invertScrollZoom) }
    }

    public var loopFolderNavigation: Bool {
        didSet { defaults.set(loopFolderNavigation, forKey: Keys.loopFolderNavigation) }
    }

    public var folderSortField: FolderSortField {
        didSet { defaults.set(folderSortField.rawValue, forKey: Keys.folderSortField) }
    }

    public var folderSortAscending: Bool {
        didSet { defaults.set(folderSortAscending, forKey: Keys.folderSortAscending) }
    }

    public var shuffleFolderOrder: Bool {
        didSet { defaults.set(shuffleFolderOrder, forKey: Keys.shuffleFolderOrder) }
    }

    public var slideshowInterval: Double {
        didSet { defaults.set(slideshowInterval, forKey: Keys.slideshowInterval) }
    }

    public var keepAwakeDuringSlideshow: Bool {
        didSet { defaults.set(keepAwakeDuringSlideshow, forKey: Keys.keepAwakeDuringSlideshow) }
    }

    public var showHUDOnHover: Bool {
        didSet { defaults.set(showHUDOnHover, forKey: Keys.showHUDOnHover) }
    }

    public var escQuitsApp: Bool {
        didSet { defaults.set(escQuitsApp, forKey: Keys.escQuitsApp) }
    }

    public var confirmBeforeDelete: Bool {
        didSet { defaults.set(confirmBeforeDelete, forKey: Keys.confirmBeforeDelete) }
    }

    public var allowImmediatePermanentDelete: Bool {
        didSet { defaults.set(allowImmediatePermanentDelete, forKey: Keys.allowImmediatePermanentDelete) }
    }

    public var neuralModelPreset: NeuralModelPreset {
        didSet { defaults.set(neuralModelPreset.rawValue, forKey: Keys.neuralModelPreset) }
    }

    public var neuralStrength: Double {
        didSet { defaults.set(neuralStrength, forKey: Keys.neuralStrength) }
    }

    private enum Keys {
        static let openInFullScreen = "openInFullScreen"
        static let upscaleSmallImages = "upscaleSmallImages"
        static let upscaleFilter = "upscaleFilter"
        static let downscaleFilter = "downscaleFilter"
        static let enableHDR = "enableHDR"
        static let canvasBackground = "canvasBackground"
        static let scrollZoomSensitivity = "scrollZoomSensitivity"
        static let invertScrollZoom = "invertScrollZoom"
        static let loopFolderNavigation = "loopFolderNavigation"
        static let folderSortField = "folderSortField"
        static let folderSortAscending = "folderSortAscending"
        static let shuffleFolderOrder = "shuffleFolderOrder"
        static let slideshowInterval = "slideshowInterval"
        static let keepAwakeDuringSlideshow = "keepAwakeDuringSlideshow"
        static let showHUDOnHover = "showHUDOnHover"
        static let escQuitsApp = "escQuitsApp"
        static let confirmBeforeDelete = "confirmBeforeDelete"
        static let allowImmediatePermanentDelete = "allowImmediatePermanentDelete"
        static let neuralModelPreset = "neuralModelPreset"
        static let neuralStrength = "neuralStrength"
    }

    private init() {
        defaults.register(defaults: [
            Keys.openInFullScreen: true,
            Keys.upscaleSmallImages: true,
            Keys.upscaleFilter: UpscaleFilter.lanczos3.rawValue,
            Keys.downscaleFilter: DownscaleFilter.lanczosMPS.rawValue,
            Keys.enableHDR: true,
            Keys.canvasBackground: CanvasBackground.black.rawValue,
            Keys.scrollZoomSensitivity: 1.0,
            Keys.invertScrollZoom: false,
            Keys.loopFolderNavigation: true,
            Keys.folderSortField: FolderSortField.name.rawValue,
            Keys.folderSortAscending: true,
            Keys.shuffleFolderOrder: false,
            Keys.slideshowInterval: 5.0,
            Keys.keepAwakeDuringSlideshow: true,
            Keys.showHUDOnHover: true,
            Keys.escQuitsApp: true,
            Keys.confirmBeforeDelete: true,
            Keys.allowImmediatePermanentDelete: false,
            Keys.neuralModelPreset: NeuralModelPreset.natural2x.rawValue,
            Keys.neuralStrength: 0.75
        ])

        self.openInFullScreen = defaults.bool(forKey: Keys.openInFullScreen)
        self.upscaleSmallImages = defaults.bool(forKey: Keys.upscaleSmallImages)
        self.upscaleFilter = UpscaleFilter(rawValue: defaults.integer(forKey: Keys.upscaleFilter)) ?? .lanczos3
        self.downscaleFilter = DownscaleFilter(rawValue: defaults.integer(forKey: Keys.downscaleFilter)) ?? .lanczosMPS
        self.enableHDR = defaults.bool(forKey: Keys.enableHDR)
        self.canvasBackground = CanvasBackground(rawValue: defaults.string(forKey: Keys.canvasBackground) ?? "") ?? .black
        self.scrollZoomSensitivity = defaults.double(forKey: Keys.scrollZoomSensitivity)
        self.invertScrollZoom = defaults.bool(forKey: Keys.invertScrollZoom)
        self.loopFolderNavigation = defaults.bool(forKey: Keys.loopFolderNavigation)
        self.folderSortField = FolderSortField(rawValue: defaults.string(forKey: Keys.folderSortField) ?? "") ?? .name
        self.folderSortAscending = defaults.bool(forKey: Keys.folderSortAscending)
        self.shuffleFolderOrder = defaults.bool(forKey: Keys.shuffleFolderOrder)
        self.slideshowInterval = max(1.0, defaults.double(forKey: Keys.slideshowInterval))
        self.keepAwakeDuringSlideshow = defaults.bool(forKey: Keys.keepAwakeDuringSlideshow)
        self.showHUDOnHover = defaults.bool(forKey: Keys.showHUDOnHover)
        self.escQuitsApp = defaults.bool(forKey: Keys.escQuitsApp)
        self.confirmBeforeDelete = defaults.bool(forKey: Keys.confirmBeforeDelete)
        self.allowImmediatePermanentDelete = defaults.bool(forKey: Keys.allowImmediatePermanentDelete)
        self.neuralModelPreset = NeuralModelPreset(rawValue: defaults.string(forKey: Keys.neuralModelPreset) ?? "") ?? .natural2x
        self.neuralStrength = defaults.double(forKey: Keys.neuralStrength)
    }
}
