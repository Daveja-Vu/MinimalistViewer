import AppKit
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers

public enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case png = "png"
    case jpeg = "jpg"
    case heic = "heic"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .png: return "PNG (Lossless)"
        case .jpeg: return "JPEG (92%)"
        case .heic: return "HEIC (92%)"
        }
    }

    public var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        }
    }

    public var fileExtension: String { rawValue }
}

public enum ExportScaleChoice: String, CaseIterable, Identifiable, Sendable {
    case nativeNeural
    case currentView
    case scale2x
    case scale4x
    case scale1x

    public var id: String { rawValue }
}

@MainActor
@Observable
public final class ExportPanelState {
    private static let lastFormatKey = "lastExportFormat"

    public var format: ExportFormat {
        didSet {
            UserDefaults.standard.set(format.rawValue, forKey: Self.lastFormatKey)
            onFormatChanged?(format)
        }
    }
    public var scaleChoice: ExportScaleChoice
    public let orientedBaseSize: CGSize
    public let currentViewScale: CGFloat
    public let nativeNeuralScale: CGFloat?
    public var onFormatChanged: ((ExportFormat) -> Void)?

    public init(
        orientedBaseSize: CGSize,
        currentViewScale: CGFloat,
        nativeNeuralScale: CGFloat?
    ) {
        let savedRaw = UserDefaults.standard.string(forKey: Self.lastFormatKey) ?? ""
        self.format = ExportFormat(rawValue: savedRaw) ?? .png
        self.orientedBaseSize = orientedBaseSize
        self.currentViewScale = currentViewScale
        self.nativeNeuralScale = nativeNeuralScale
        if nativeNeuralScale != nil {
            self.scaleChoice = .nativeNeural
        } else {
            self.scaleChoice = .currentView
        }
    }

    public var availableScaleChoices: [ExportScaleChoice] {
        var choices: [ExportScaleChoice] = []
        if nativeNeuralScale != nil {
            choices.append(.nativeNeural)
        }
        choices.append(.currentView)
        choices.append(.scale2x)
        choices.append(.scale4x)
        choices.append(.scale1x)
        return choices
    }

    public func resolvedScale(for choice: ExportScaleChoice) -> CGFloat {
        switch choice {
        case .nativeNeural: return nativeNeuralScale ?? 2.0
        case .currentView: return currentViewScale
        case .scale2x: return 2.0
        case .scale4x: return 4.0
        case .scale1x: return 1.0
        }
    }

    public var selectedScale: CGFloat {
        resolvedScale(for: scaleChoice)
    }

    public func label(for choice: ExportScaleChoice) -> String {
        let s = resolvedScale(for: choice)
        let w = max(1, Int((orientedBaseSize.width * s).rounded()))
        let h = max(1, Int((orientedBaseSize.height * s).rounded()))
        switch choice {
        case .nativeNeural:
            let factorStr = Int(s.rounded())
            return "Native Neural \(factorStr)× (\(w)×\(h))"
        case .currentView:
            let pct = Int((s * 100).rounded())
            return "Current View \(pct)% (\(w)×\(h))"
        case .scale2x:
            return "2× (\(w)×\(h))"
        case .scale4x:
            return "4× (\(w)×\(h))"
        case .scale1x:
            return "Original 1× (\(w)×\(h))"
        }
    }
}

public struct ExportAccessoryView: View {
    @Bindable var state: ExportPanelState

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("Format:")
                    .frame(width: 56, alignment: .trailing)
                Picker("", selection: $state.format) {
                    ForEach(ExportFormat.allCases) { fmt in
                        Text(fmt.displayName).tag(fmt)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            HStack(spacing: 12) {
                Text("Size:")
                    .frame(width: 56, alignment: .trailing)
                Picker("", selection: $state.scaleChoice) {
                    ForEach(state.availableScaleChoices) { choice in
                        Text(state.label(for: choice)).tag(choice)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .frame(width: 440)
    }
}

public enum ImageExporter {
    public static func write(cgImage: CGImage, to url: URL, format: ExportFormat) async throws {
        try await Task.detached(priority: .userInitiated) {
            let uti = format.utType.identifier as CFString
            guard let destination = CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil) else {
                throw NSError(
                    domain: "MinimalistViewer.Export",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "Could not create image file at \(url.lastPathComponent)."]
                )
            }

            var options: [CFString: Any] = [:]
            if format == .jpeg || format == .heic {
                options[kCGImageDestinationLossyCompressionQuality] = 0.92
            }

            CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                throw NSError(
                    domain: "MinimalistViewer.Export",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Failed to encode \(url.lastPathComponent)."]
                )
            }
        }.value
    }
}
