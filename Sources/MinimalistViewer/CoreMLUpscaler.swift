import Foundation
import CoreML
import CoreVideo
import CoreGraphics
import Observation

public enum CoreMLUpscaleError: LocalizedError, Sendable {
    case modelNotInstalled
    case invalidModelIO(String)
    case downloadFailed(String)
    case pixelBufferCreationFailed
    case predictionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .modelNotInstalled:
            return "No Neural Engine upscaler model is installed."
        case .invalidModelIO(let detail):
            return "Incompatible Core ML model: \(detail)"
        case .downloadFailed(let detail):
            return "Download failed: \(detail)"
        case .pixelBufferCreationFailed:
            return "Failed to allocate CoreVideo pixel buffer."
        case .predictionFailed(let detail):
            return "Core ML prediction failed: \(detail)"
        }
    }
}

private struct HFFileEntry: Decodable {
    let type: String
    let path: String
    let size: Int64?
}

/// Manages downloading, importing, compiling, and switching between Core ML super-resolution models.
@MainActor
@Observable
public final class CoreMLModelManager {
    public static let shared = CoreMLModelManager()

    public static let qualityModelURL = URL(string: "https://huggingface.co/zimageapp/CoreML-Models/resolve/main/realesrgan512.mlmodel")!
    public static let fastHFRepos = [
        "VincentGOURBIN/RealESRGAN-CoreML",
        "arraypress/upscale-realesrgan"
    ]

    public private(set) var installedPresets: Set<NeuralModelPreset> = []
    public private(set) var customModelName: String = ""
    public private(set) var isBusy: Bool = false
    public private(set) var activeDownloadPreset: NeuralModelPreset? = nil
    public private(set) var downloadProgress: Double = 0.0
    public private(set) var statusText: String = ""
    public private(set) var errorText: String? = nil

    private let modelsDirectory: URL
    private let customNameKey = "coreMLCustomModelName"
    private var activeTask: Task<Void, Never>?

    private init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        self.modelsDirectory = appSupport
            .appendingPathComponent("MinimalistViewer", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)

        // Migrate legacy Upscaler.mlmodelc -> quality.mlmodelc so existing downloads are preserved
        let legacyURL = modelsDirectory.appendingPathComponent("Upscaler.mlmodelc", isDirectory: true)
        let qualityURL = modelPath(for: .qualityX4Plus)
        if FileManager.default.fileExists(atPath: legacyURL.path) &&
            !FileManager.default.fileExists(atPath: qualityURL.path) {
            try? FileManager.default.moveItem(at: legacyURL, to: qualityURL)
        }

        refreshInstallationStatus()
    }

    public func modelPath(for preset: NeuralModelPreset) -> URL {
        modelsDirectory.appendingPathComponent("\(preset.rawValue).mlmodelc", isDirectory: true)
    }

    public var bundledNatural2xURL: URL? {
        if let bundleRes = Bundle.main.resourceURL?
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("2xNomosUni_span_multijpg.mlpackage", isDirectory: true),
           FileManager.default.fileExists(atPath: bundleRes.path) {
            return bundleRes
        }
        let devRes = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/Models/2xNomosUni_span_multijpg.mlpackage", isDirectory: true)
        if FileManager.default.fileExists(atPath: devRes.path) {
            return devRes
        }
        return nil
    }

    public func isInstalled(_ preset: NeuralModelPreset) -> Bool {
        if preset == .natural2x {
            return FileManager.default.fileExists(atPath: modelPath(for: .natural2x).path) || bundledNatural2xURL != nil
        }
        return installedPresets.contains(preset)
    }

    public var activeModelURL: URL? {
        let preset = AppSettings.shared.neuralModelPreset
        let compiled = modelPath(for: preset)
        if FileManager.default.fileExists(atPath: compiled.path) {
            return compiled
        }
        if preset == .natural2x {
            return bundledNatural2xURL
        }
        return nil
    }

    public func refreshInstallationStatus() {
        var found: Set<NeuralModelPreset> = []
        for preset in NeuralModelPreset.allCases {
            if FileManager.default.fileExists(atPath: modelPath(for: preset).path) ||
                (preset == .natural2x && bundledNatural2xURL != nil) {
                found.insert(preset)
            }
        }
        self.installedPresets = found
        self.customModelName = UserDefaults.standard.string(forKey: customNameKey) ?? "Custom Model"
    }

    public func download(preset: NeuralModelPreset) {
        guard !isBusy else { return }
        isBusy = true
        activeDownloadPreset = preset
        downloadProgress = 0
        errorText = nil
        statusText = "Preparing download for \(preset.displayName)…"

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                switch preset {
                case .natural2x:
                    break
                case .fastX4v3:
                    try await self.downloadFastX4v3FromHuggingFace()
                case .qualityX4Plus:
                    self.statusText = "Downloading Real-ESRGAN x4plus…"
                    let tempFile = try await self.downloadSingleFile(from: Self.qualityModelURL, ext: "mlmodel")
                    defer { try? FileManager.default.removeItem(at: tempFile) }
                    guard !Task.isCancelled else { self.finishBusy(); return }
                    self.statusText = "Compiling model for Apple Neural Engine…"
                    self.downloadProgress = 1.0
                    try await self.compileAndInstall(from: tempFile, preset: .qualityX4Plus)
                case .custom:
                    break
                }

                self.statusText = ""
                self.errorText = nil
                self.refreshInstallationStatus()
                AppSettings.shared.neuralModelPreset = preset
                await CoreMLUpscaler.shared.warmUp(modelURL: self.modelPath(for: preset))
            } catch is CancellationError {
                self.statusText = ""
            } catch {
                self.statusText = ""
                self.errorText = error.localizedDescription
            }
            self.finishBusy()
        }
    }

    public func cancelDownload() {
        activeTask?.cancel()
        activeTask = nil
        finishBusy()
        statusText = ""
    }

    public func importCustomModel(from sourceURL: URL) {
        guard !isBusy else { return }
        isBusy = true
        activeDownloadPreset = .custom
        downloadProgress = 0
        errorText = nil
        statusText = "Compiling \(sourceURL.lastPathComponent)…"

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let name = sourceURL.deletingPathExtension().lastPathComponent
                try await self.compileAndInstall(from: sourceURL, preset: .custom)
                UserDefaults.standard.set(name, forKey: self.customNameKey)
                self.statusText = ""
                self.errorText = nil
                self.refreshInstallationStatus()
                AppSettings.shared.neuralModelPreset = .custom
                await CoreMLUpscaler.shared.warmUp(modelURL: self.modelPath(for: .custom))
            } catch {
                self.statusText = ""
                self.errorText = error.localizedDescription
            }
            self.finishBusy()
        }
    }

    public func removeModel(for preset: NeuralModelPreset) {
        guard !isBusy else { return }
        let url = modelPath(for: preset)
        try? FileManager.default.removeItem(at: url)
        if preset == .custom {
            UserDefaults.standard.removeObject(forKey: customNameKey)
        }
        errorText = nil
        statusText = ""
        refreshInstallationStatus()
        Task {
            await CoreMLUpscaler.shared.evictModel(at: url)
        }
    }

    private func finishBusy() {
        isBusy = false
        activeDownloadPreset = nil
        downloadProgress = 0
    }

    // MARK: - Hugging Face Fast x4v3 Downloader (.mlpackage or .zip)

    private func downloadFastX4v3FromHuggingFace() async throws {
        var lastError: Error = CoreMLUpscaleError.downloadFailed("Could not locate RealESRGAN-x4v3 on Hugging Face.")

        for repo in Self.fastHFRepos {
            if Task.isCancelled { throw CancellationError() }
            do {
                self.statusText = "Fetching model manifest from \(repo)…"
                let apiURL = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main?recursive=true")!
                let (jsonData, response) = try await URLSession.shared.data(from: apiURL)
                guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                    continue
                }
                let entries = try JSONDecoder().decode([HFFileEntry].self, from: jsonData)
                let files = entries.filter { $0.type == "file" }

                // Prefer a zipped x4v3 package if available
                if let zipEntry = files.first(where: {
                    let lower = $0.path.lowercased()
                    return lower.contains("x4v3") && !lower.contains("denoise") && !lower.contains("wdn") && lower.hasSuffix(".zip")
                }) {
                    let encodedPath = zipEntry.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? zipEntry.path
                    let fileURL = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(encodedPath)")!
                    self.statusText = "Downloading \(URL(fileURLWithPath: zipEntry.path).lastPathComponent)…"
                    let zipTemp = try await self.downloadSingleFile(from: fileURL, ext: "zip")
                    defer { try? FileManager.default.removeItem(at: zipTemp) }

                    self.statusText = "Extracting & compiling for Apple Neural Engine…"
                    self.downloadProgress = 1.0
                    let extractDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    defer { try? FileManager.default.removeItem(at: extractDir) }
                    try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

                    try await Self.unzipArchive(zipTemp, to: extractDir)
                    guard let modelBundle = Self.findModelBundle(in: extractDir) else {
                        throw CoreMLUpscaleError.downloadFailed("No .mlpackage or .mlmodel found in archive.")
                    }
                    try await self.compileAndInstall(from: modelBundle, preset: .fastX4v3)
                    return
                }

                // Otherwise download the .mlpackage directory tree directly
                let packageDirs = Set(files.compactMap { entry -> String? in
                    let parts = entry.path.split(separator: "/")
                    guard let idx = parts.firstIndex(where: { $0.lowercased().hasSuffix(".mlpackage") }) else { return nil }
                    let pkgName = parts[idx].lowercased()
                    guard pkgName.contains("x4v3") && !pkgName.contains("denoise") && !pkgName.contains("wdn") else { return nil }
                    return parts[0...idx].joined(separator: "/")
                })

                if let pkgPrefix = packageDirs.sorted().first {
                    let pkgFiles = files.filter { $0.path.hasPrefix(pkgPrefix + "/") }
                    guard !pkgFiles.isEmpty else { continue }

                    let totalBytes = max(1, pkgFiles.reduce(Int64(0)) { $0 + ($1.size ?? 0) })
                    var downloadedBytes: Int64 = 0

                    let stagingRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
                    let pkgLocalURL = stagingRoot.appendingPathComponent("RealESRGAN-x4v3.mlpackage", isDirectory: true)
                    defer { try? FileManager.default.removeItem(at: stagingRoot) }

                    self.statusText = "Downloading Real-ESRGAN x4v3 (FP16)…"

                    for file in pkgFiles {
                        if Task.isCancelled { throw CancellationError() }
                        let relPath = String(file.path.dropFirst(pkgPrefix.count + 1))
                        let destFile = pkgLocalURL.appendingPathComponent(relPath)
                        try FileManager.default.createDirectory(at: destFile.deletingLastPathComponent(), withIntermediateDirectories: true)

                        let encodedPath = file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file.path
                        let remoteURL = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(encodedPath)")!
                        let fileExpected = file.size ?? 0
                        let baseDone = downloadedBytes

                        let tempDL = try await self.downloadSingleFile(from: remoteURL, ext: "tmp") { fileFrac in
                            let current = Double(baseDone) + Double(fileExpected) * fileFrac
                            self.downloadProgress = min(0.99, current / Double(totalBytes))
                        }
                        if FileManager.default.fileExists(atPath: destFile.path) {
                            try FileManager.default.removeItem(at: destFile)
                        }
                        try FileManager.default.moveItem(at: tempDL, to: destFile)
                        downloadedBytes += fileExpected
                        self.downloadProgress = min(0.99, Double(downloadedBytes) / Double(totalBytes))
                    }

                    self.statusText = "Compiling FP16 model for Apple Neural Engine…"
                    self.downloadProgress = 1.0
                    try await self.compileAndInstall(from: pkgLocalURL, preset: .fastX4v3)
                    return
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }

        throw lastError
    }

    private func downloadSingleFile(
        from url: URL,
        ext: String,
        progressHandler: (@MainActor (Double) -> Void)? = nil
    ) async throws -> URL {
        let delegate = DownloadProgressDelegate { [weak self] fraction in
            Task { @MainActor [weak self] in
                if let handler = progressHandler {
                    handler(fraction)
                } else {
                    self?.downloadProgress = fraction
                }
            }
        }
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        let (tempURL, response) = try await session.download(from: url)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            try? FileManager.default.removeItem(at: tempURL)
            throw CoreMLUpscaleError.downloadFailed("HTTP \(http.statusCode)")
        }

        let stagedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
        try FileManager.default.moveItem(at: tempURL, to: stagedURL)
        return stagedURL
    }

    private static func unzipArchive(_ zipURL: URL, to destination: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            proc.arguments = ["-x", "-k", zipURL.path, destination.path]
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else {
                throw CoreMLUpscaleError.downloadFailed("Failed to extract model archive.")
            }
        }.value
    }

    private static func findModelBundle(in root: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        for case let url as URL in enumerator {
            let ext = url.pathExtension.lowercased()
            if ext == "mlpackage" || ext == "mlmodel" || ext == "mlmodelc" {
                return url
            }
        }
        return nil
    }

    private func compileAndInstall(from sourceURL: URL, preset: NeuralModelPreset) async throws {
        let destDir = self.modelsDirectory
        let destURL = self.modelPath(for: preset)

        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

            let ext = sourceURL.pathExtension.lowercased()
            let compiledTemp: URL
            let shouldDeleteCompiledTemp: Bool

            if ext == "mlmodelc" {
                compiledTemp = sourceURL
                shouldDeleteCompiledTemp = false
            } else {
                compiledTemp = try MLModel.compileModel(at: sourceURL)
                shouldDeleteCompiledTemp = true
            }

            defer {
                if shouldDeleteCompiledTemp {
                    try? FileManager.default.removeItem(at: compiledTemp)
                }
            }

            // Validate the compiled model loads cleanly before installing
            let testConfig = MLModelConfiguration()
            testConfig.computeUnits = .all
            _ = try MLModel(contentsOf: compiledTemp, configuration: testConfig)

            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: compiledTemp, to: destURL)
        }.value
    }
}

private final class DownloadProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let onProgress: @Sendable (Double) -> Void

    init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
        onProgress(fraction)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Handled by async download(from:)
    }
}

/// Runs tiled Core ML super-resolution inference on the Apple Neural Engine / GPU with LRU result caching.
public actor CoreMLUpscaler {
    public static let shared = CoreMLUpscaler()

    private struct ModelSpec {
        let modelURL: URL
        let model: MLModel
        let inputName: String
        let outputName: String
        let inputIsImage: Bool
        let inputDataType: MLMultiArrayDataType
        let outputIsImage: Bool
        let tileWidth: Int
        let tileHeight: Int
        let scaleFactor: Int
    }

    private struct CacheKey: Hashable {
        let imageURL: URL
        let modelURL: URL
    }

    private struct CacheEntry {
        let frame: DecodedFrame
        var lastAccess: UInt64
    }

    private var spec: ModelSpec?
    private var resultCache: [CacheKey: CacheEntry] = [:]
    private var accessCounter: UInt64 = 0
    private let maxCachedResults = 4
    private let maxCacheBytes = 256 * 1024 * 1024

    public func warmUp(modelURL: URL) {
        _ = try? loadSpecIfNeeded(modelURL: modelURL)
    }

    public func evictModel(at modelURL: URL) {
        if spec?.modelURL == modelURL {
            spec = nil
        }
        resultCache = resultCache.filter { $0.key.modelURL != modelURL }
    }

    public func evictImage(at imageURL: URL) {
        let std = imageURL.standardizedFileURL
        resultCache = resultCache.filter { $0.key.imageURL != std }
    }

    public func cachedResult(for imageURL: URL, modelURL: URL) -> DecodedFrame? {
        let key = CacheKey(imageURL: imageURL.standardizedFileURL, modelURL: modelURL)
        guard var entry = resultCache[key] else { return nil }
        accessCounter += 1
        entry.lastAccess = accessCounter
        resultCache[key] = entry
        return entry.frame
    }

    private func storeInCache(_ frame: DecodedFrame, imageURL: URL, modelURL: URL) {
        accessCounter += 1
        let key = CacheKey(imageURL: imageURL.standardizedFileURL, modelURL: modelURL)
        resultCache[key] = CacheEntry(frame: frame, lastAccess: accessCounter)
        evictCacheIfNeeded()
    }

    private func evictCacheIfNeeded() {
        func totalBytes() -> Int {
            resultCache.values.reduce(0) { $0 + $1.frame.pixels.count }
        }
        while resultCache.count > maxCachedResults || (resultCache.count > 1 && totalBytes() > maxCacheBytes) {
            guard let oldest = resultCache.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key else {
                break
            }
            resultCache.removeValue(forKey: oldest)
        }
    }

    private func loadSpecIfNeeded(modelURL: URL) throws -> ModelSpec {
        if let existing = spec, existing.modelURL == modelURL {
            return existing
        }

        // If given an uncompiled bundled .mlpackage, compile once into Application Support cache
        let loadURL: URL
        if modelURL.pathExtension.lowercased() != "mlmodelc" {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            let cacheDir = appSupport
                .appendingPathComponent("MinimalistViewer", isDirectory: true)
                .appendingPathComponent("Models", isDirectory: true)
            let cachedCompiled = cacheDir.appendingPathComponent("natural2x.mlmodelc", isDirectory: true)
            if FileManager.default.fileExists(atPath: cachedCompiled.path) {
                loadURL = cachedCompiled
            } else {
                try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
                let compiledTemp = try MLModel.compileModel(at: modelURL)
                defer { try? FileManager.default.removeItem(at: compiledTemp) }
                if FileManager.default.fileExists(atPath: cachedCompiled.path) {
                    try FileManager.default.removeItem(at: cachedCompiled)
                }
                try FileManager.default.copyItem(at: compiledTemp, to: cachedCompiled)
                loadURL = cachedCompiled
            }
        } else {
            loadURL = modelURL
        }

        let config = MLModelConfiguration()
        config.computeUnits = .all // Prioritizes Apple Neural Engine + GPU
        let model = try MLModel(contentsOf: loadURL, configuration: config)

        let inputs = model.modelDescription.inputDescriptionsByName
        let outputs = model.modelDescription.outputDescriptionsByName

        guard let (inName, inDesc) = inputs.first,
              let (outName, outDesc) = outputs.first else {
            throw CoreMLUpscaleError.invalidModelIO("Model must have an image or tensor input and output.")
        }

        let inW: Int
        let inH: Int
        let inputIsImage: Bool
        var inputDataType: MLMultiArrayDataType = .float32

        switch inDesc.type {
        case .image:
            guard let constraint = inDesc.imageConstraint else {
                throw CoreMLUpscaleError.invalidModelIO("Missing input image constraint.")
            }
            inW = constraint.pixelsWide
            inH = constraint.pixelsHigh
            inputIsImage = true
        case .multiArray:
            guard let constraint = inDesc.multiArrayConstraint, constraint.shape.count >= 4 else {
                throw CoreMLUpscaleError.invalidModelIO("Expected 4D [1, 3, H, W] input tensor.")
            }
            inH = constraint.shape[constraint.shape.count - 2].intValue
            inW = constraint.shape[constraint.shape.count - 1].intValue
            inputDataType = constraint.dataType
            inputIsImage = false
        default:
            throw CoreMLUpscaleError.invalidModelIO("Unsupported input type.")
        }

        let outW: Int
        let outH: Int
        let outputIsImage: Bool

        switch outDesc.type {
        case .image:
            guard let constraint = outDesc.imageConstraint else {
                throw CoreMLUpscaleError.invalidModelIO("Missing output image constraint.")
            }
            outW = constraint.pixelsWide
            outH = constraint.pixelsHigh
            outputIsImage = true
        case .multiArray:
            guard let constraint = outDesc.multiArrayConstraint, constraint.shape.count >= 4 else {
                throw CoreMLUpscaleError.invalidModelIO("Expected 4D [1, 3, H, W] output tensor.")
            }
            outH = constraint.shape[constraint.shape.count - 2].intValue
            outW = constraint.shape[constraint.shape.count - 1].intValue
            outputIsImage = false
        default:
            throw CoreMLUpscaleError.invalidModelIO("Unsupported output type.")
        }

        guard inW > 0, inH > 0, outW >= inW, outH >= inH else {
            throw CoreMLUpscaleError.invalidModelIO("Invalid dimensions (\(inW)×\(inH) → \(outW)×\(outH)).")
        }

        let scaleFactor = max(1, outW / inW)
        let loaded = ModelSpec(
            modelURL: modelURL,
            model: model,
            inputName: inName,
            outputName: outName,
            inputIsImage: inputIsImage,
            inputDataType: inputDataType,
            outputIsImage: outputIsImage,
            tileWidth: inW,
            tileHeight: inH,
            scaleFactor: scaleFactor
        )
        self.spec = loaded
        return loaded
    }

    /// Super-resolves a decoded RGBA8 frame using overlapped tiling on the Neural Engine.
    public func upscale(frame: DecodedFrame, imageURL: URL, modelURL: URL) throws -> DecodedFrame {
        if let cached = cachedResult(for: imageURL, modelURL: modelURL) {
            return cached
        }

        let spec = try loadSpecIfNeeded(modelURL: modelURL)
        let srcW = frame.width
        let srcH = frame.height
        let s = spec.scaleFactor

        let outW = srcW * s
        let outH = srcH * s
        let outBytesPerRow = (outW * 4 + 63) & ~63
        var outData = Data(count: outBytesPerRow * outH)

        let tileW = spec.tileWidth
        let tileH = spec.tileHeight
        let overlapX = srcW > tileW ? min(16, tileW / 8) : 0
        let overlapY = srcH > tileH ? min(16, tileH / 8) : 0
        let stepX = max(1, tileW - overlapX * 2)
        let stepY = max(1, tileH - overlapY * 2)

        let tilesX = max(1, Int(ceil(Double(srcW) / Double(stepX))))
        let tilesY = max(1, Int(ceil(Double(srcH) / Double(stepY))))

        for ty in 0..<tilesY {
            for tx in 0..<tilesX {
                if Task.isCancelled {
                    throw CancellationError()
                }

                let keepStartX = tx * stepX
                let keepStartY = ty * stepY
                let keepEndX = min(srcW, keepStartX + stepX)
                let keepEndY = min(srcH, keepStartY + stepY)

                let tileOriginX = keepStartX - overlapX
                let tileOriginY = keepStartY - overlapY

                let tileOutRGBA = try runSingleTile(
                    spec: spec,
                    sourceFrame: frame,
                    originX: tileOriginX,
                    originY: tileOriginY
                )

                let outTileW = tileW * s
                let srcOffsetX = (keepStartX - tileOriginX) * s
                let srcOffsetY = (keepStartY - tileOriginY) * s
                let copyW = (keepEndX - keepStartX) * s
                let copyH = (keepEndY - keepStartY) * s
                let dstStartX = keepStartX * s
                let dstStartY = keepStartY * s

                outData.withUnsafeMutableBytes { dstRaw in
                    tileOutRGBA.withUnsafeBytes { srcRaw in
                        guard let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                              let srcBase = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                            return
                        }
                        for row in 0..<copyH {
                            let srcRowPtr = srcBase + ((srcOffsetY + row) * outTileW + srcOffsetX) * 4
                            let dstRowPtr = dstBase + (dstStartY + row) * outBytesPerRow + dstStartX * 4
                            memcpy(dstRowPtr, srcRowPtr, copyW * 4)
                        }
                    }
                }
            }
        }

        let resultFrame = DecodedFrame(
            pixels: outData,
            width: outW,
            height: outH,
            bytesPerRow: outBytesPerRow,
            duration: frame.duration
        )
        storeInCache(resultFrame, imageURL: imageURL, modelURL: modelURL)
        return resultFrame
    }

    private func runSingleTile(
        spec: ModelSpec,
        sourceFrame: DecodedFrame,
        originX: Int,
        originY: Int
    ) throws -> Data {
        let tileW = spec.tileWidth
        let tileH = spec.tileHeight
        let srcW = sourceFrame.width
        let srcH = sourceFrame.height
        let srcStride = sourceFrame.bytesPerRow

        let inputValue: MLFeatureValue
        if spec.inputIsImage {
            var pbOpt: CVPixelBuffer?
            let attrs: [CFString: Any] = [
                kCVPixelBufferCGImageCompatibilityKey: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                kCVPixelBufferMetalCompatibilityKey: true
            ]
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                tileW,
                tileH,
                kCVPixelFormatType_32BGRA,
                attrs as CFDictionary,
                &pbOpt
            )
            guard status == kCVReturnSuccess, let pb = pbOpt else {
                throw CoreMLUpscaleError.pixelBufferCreationFailed
            }

            CVPixelBufferLockBaseAddress(pb, [])
            defer { CVPixelBufferUnlockBaseAddress(pb, []) }

            let dstStride = CVPixelBufferGetBytesPerRow(pb)
            if let dstBase = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) {
                sourceFrame.pixels.withUnsafeBytes { srcRaw in
                    guard let srcBase = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                    for y in 0..<tileH {
                        let sy = min(max(originY + y, 0), srcH - 1)
                        let srcRow = srcBase + sy * srcStride
                        let dstRow = dstBase + y * dstStride
                        for x in 0..<tileW {
                            let sx = min(max(originX + x, 0), srcW - 1)
                            let sp = srcRow + sx * 4
                            let dp = dstRow + x * 4
                            dp[0] = sp[2]
                            dp[1] = sp[1]
                            dp[2] = sp[0]
                            dp[3] = 255
                        }
                    }
                }
            }
            inputValue = MLFeatureValue(pixelBuffer: pb)
        } else {
            let useFP16 = (spec.inputDataType == .float16)
            let array = try MLMultiArray(
                shape: [1, 3, NSNumber(value: tileH), NSNumber(value: tileW)],
                dataType: useFP16 ? .float16 : .float32
            )
            let planeSize = tileW * tileH
            let inv255: Float = 1.0 / 255.0

            sourceFrame.pixels.withUnsafeBytes { srcRaw in
                guard let srcBase = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                if useFP16 {
                    let ptr = array.dataPointer.assumingMemoryBound(to: Float16.self)
                    for y in 0..<tileH {
                        let sy = min(max(originY + y, 0), srcH - 1)
                        let srcRow = srcBase + sy * srcStride
                        for x in 0..<tileW {
                            let sx = min(max(originX + x, 0), srcW - 1)
                            let sp = srcRow + sx * 4
                            let idx = y * tileW + x
                            ptr[idx] = Float16(Float(sp[0]) * inv255)
                            ptr[planeSize + idx] = Float16(Float(sp[1]) * inv255)
                            ptr[planeSize * 2 + idx] = Float16(Float(sp[2]) * inv255)
                        }
                    }
                } else {
                    let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
                    for y in 0..<tileH {
                        let sy = min(max(originY + y, 0), srcH - 1)
                        let srcRow = srcBase + sy * srcStride
                        for x in 0..<tileW {
                            let sx = min(max(originX + x, 0), srcW - 1)
                            let sp = srcRow + sx * 4
                            let idx = y * tileW + x
                            ptr[idx] = Float(sp[0]) * inv255
                            ptr[planeSize + idx] = Float(sp[1]) * inv255
                            ptr[planeSize * 2 + idx] = Float(sp[2]) * inv255
                        }
                    }
                }
            }
            inputValue = MLFeatureValue(multiArray: array)
        }

        let provider = try MLDictionaryFeatureProvider(dictionary: [spec.inputName: inputValue])
        let result = try spec.model.prediction(from: provider)

        guard let outFeature = result.featureValue(for: spec.outputName) else {
            throw CoreMLUpscaleError.predictionFailed("Missing output '\(spec.outputName)'")
        }

        let outW = tileW * spec.scaleFactor
        let outH = tileH * spec.scaleFactor
        var outRGBA = Data(count: outW * outH * 4)

        if spec.outputIsImage, let outPB = outFeature.imageBufferValue {
            CVPixelBufferLockBaseAddress(outPB, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(outPB, .readOnly) }

            let pbW = CVPixelBufferGetWidth(outPB)
            let pbH = CVPixelBufferGetHeight(outPB)
            let pbStride = CVPixelBufferGetBytesPerRow(outPB)
            let pixelFormat = CVPixelBufferGetPixelFormatType(outPB)
            let copyW = min(outW, pbW)
            let copyH = min(outH, pbH)

            if let srcBase = CVPixelBufferGetBaseAddress(outPB)?.assumingMemoryBound(to: UInt8.self) {
                outRGBA.withUnsafeMutableBytes { dstRaw in
                    guard let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                    let isBGRA = (pixelFormat == kCVPixelFormatType_32BGRA)
                    let isARGB = (pixelFormat == kCVPixelFormatType_32ARGB)
                    for y in 0..<copyH {
                        let srcRow = srcBase + y * pbStride
                        let dstRow = dstBase + y * outW * 4
                        for x in 0..<copyW {
                            let sp = srcRow + x * 4
                            let dp = dstRow + x * 4
                            if isBGRA {
                                dp[0] = sp[2]; dp[1] = sp[1]; dp[2] = sp[0]; dp[3] = 255
                            } else if isARGB {
                                dp[0] = sp[1]; dp[1] = sp[2]; dp[2] = sp[3]; dp[3] = 255
                            } else {
                                dp[0] = sp[0]; dp[1] = sp[1]; dp[2] = sp[2]; dp[3] = 255
                            }
                        }
                    }
                }
            }
        } else if let outArr = outFeature.multiArrayValue {
            let planeSize = outW * outH
            outRGBA.withUnsafeMutableBytes { dstRaw in
                guard let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                switch outArr.dataType {
                case .float16:
                    let ptr = outArr.dataPointer.assumingMemoryBound(to: Float16.self)
                    let sampleMax = max(Float(ptr[0]), max(Float(ptr[planeSize / 2]), Float(ptr[planeSize - 1])))
                    let mult: Float = sampleMax > 2.0 ? 1.0 : 255.0
                    for i in 0..<planeSize {
                        let dp = dstBase + i * 4
                        dp[0] = UInt8(min(max(Float(ptr[i]) * mult, 0), 255))
                        dp[1] = UInt8(min(max(Float(ptr[planeSize + i]) * mult, 0), 255))
                        dp[2] = UInt8(min(max(Float(ptr[planeSize * 2 + i]) * mult, 0), 255))
                        dp[3] = 255
                    }
                case .float32:
                    let ptr = outArr.dataPointer.assumingMemoryBound(to: Float.self)
                    let sampleMax = max(ptr[0], max(ptr[planeSize / 2], ptr[planeSize - 1]))
                    let mult: Float = sampleMax > 2.0 ? 1.0 : 255.0
                    for i in 0..<planeSize {
                        let dp = dstBase + i * 4
                        dp[0] = UInt8(min(max(ptr[i] * mult, 0), 255))
                        dp[1] = UInt8(min(max(ptr[planeSize + i] * mult, 0), 255))
                        dp[2] = UInt8(min(max(ptr[planeSize * 2 + i] * mult, 0), 255))
                        dp[3] = 255
                    }
                default:
                    for i in 0..<planeSize {
                        let r = outArr[i].floatValue
                        let g = outArr[planeSize + i].floatValue
                        let b = outArr[planeSize * 2 + i].floatValue
                        let mult: Float = (r > 2.0 || g > 2.0 || b > 2.0) ? 1.0 : 255.0
                        let dp = dstBase + i * 4
                        dp[0] = UInt8(min(max(r * mult, 0), 255))
                        dp[1] = UInt8(min(max(g * mult, 0), 255))
                        dp[2] = UInt8(min(max(b * mult, 0), 255))
                        dp[3] = 255
                    }
                }
            }
        } else {
            throw CoreMLUpscaleError.predictionFailed("Unsupported output feature type.")
        }

        return outRGBA
    }
}
