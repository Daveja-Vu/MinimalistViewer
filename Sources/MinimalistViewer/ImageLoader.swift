import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public enum DecodedPixelFormat: Sendable {
    case rgba8SRGB
    case rgba16Float
}

public struct DecodedFrame: Sendable {
    public let pixels: Data
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public let duration: TimeInterval
    public let pixelFormat: DecodedPixelFormat

    public init(
        pixels: Data,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        duration: TimeInterval,
        pixelFormat: DecodedPixelFormat = .rgba8SRGB
    ) {
        self.pixels = pixels
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.duration = duration
        self.pixelFormat = pixelFormat
    }
}

public struct LoadedImage: Sendable {
    public let url: URL
    public let width: Int
    public let height: Int
    public let frames: [DecodedFrame]
    public let fileSizeBytes: Int64
    public let formatName: String
    public let isLocalVolume: Bool
    public let isHDR: Bool

    public var isAnimated: Bool { frames.count > 1 }
}

public enum ImageLoadError: LocalizedError, Sendable {
    case unreadableFile(URL)
    case unsupportedOrCorrupt(URL)
    case decodeFailed(URL)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let url):
            return "Could not read \(url.lastPathComponent)"
        case .unsupportedOrCorrupt(let url):
            return "Unsupported or corrupt image: \(url.lastPathComponent)"
        case .decodeFailed(let url):
            return "Failed to decode \(url.lastPathComponent)"
        }
    }
}

public enum SupportedImageTypes {
    /// Common raster image extensions (explicitly excluding camera RAW formats).
    public static let extensions: Set<String> = [
        "jpg", "jpeg", "jpe",
        "png",
        "heic", "heif", "hif",
        "gif",
        "webp",
        "avif",
        "tif", "tiff",
        "bmp",
        "ico",
        "jp2"
    ]

    public static let contentTypes: [UTType] = [
        .jpeg, .png, .heic, .heif, .gif, .webP, .tiff, .bmp, .ico,
        UTType("public.avif"),
        UTType("public.jpeg-2000")
    ].compactMap { $0 }

    public static func isSupported(url: URL) -> Bool {
        extensions.contains(url.pathExtension.lowercased())
    }
}

/// Hardware-accelerated ImageIO decoder and LRU cache with remote-share-safe I/O.
public actor ImageLoader {
    public static let shared = ImageLoader()

    private struct CacheEntry {
        let image: LoadedImage
        var lastAccess: UInt64
    }

    private var cache: [URL: CacheEntry] = [:]
    private var accessCounter: UInt64 = 0
    private let maxCachedImages = 6
    private let maxCacheBytes = 512 * 1024 * 1024 // 512 MB budget

    private var prefetchTasks: [URL: Task<Void, Never>] = [:]

    public func load(url: URL) async throws -> LoadedImage {
        let standardized = url.standardizedFileURL
        if var entry = cache[standardized] {
            accessCounter += 1
            entry.lastAccess = accessCounter
            cache[standardized] = entry
            return entry.image
        }

        let image = try await Task.detached(priority: .userInitiated) {
            try Self.decodeFromDisk(url: standardized)
        }.value

        insertIntoCache(image)
        return image
    }

    public func prefetch(urls: [URL]) {
        let targets = Set(urls.map(\.standardizedFileURL))
        // Cancel prefetch tasks no longer needed
        for (url, task) in prefetchTasks where !targets.contains(url) {
            task.cancel()
            prefetchTasks.removeValue(forKey: url)
        }

        for url in targets {
            if cache[url] != nil || prefetchTasks[url] != nil { continue }
            prefetchTasks[url] = Task(priority: .utility) {
                defer {
                    self.clearPrefetchTask(for: url)
                }
                guard !Task.isCancelled else { return }
                if let image = try? await Task.detached(priority: .utility, operation: {
                    try Self.decodeFromDisk(url: url)
                }).value {
                    if !Task.isCancelled {
                        self.insertIntoCache(image)
                    }
                }
            }
        }
    }

    public func evict(url: URL) {
        let standardized = url.standardizedFileURL
        cache.removeValue(forKey: standardized)
        prefetchTasks[standardized]?.cancel()
        prefetchTasks.removeValue(forKey: standardized)
    }

    private func clearPrefetchTask(for url: URL) {
        prefetchTasks.removeValue(forKey: url)
    }

    private func insertIntoCache(_ image: LoadedImage) {
        accessCounter += 1
        cache[image.url] = CacheEntry(image: image, lastAccess: accessCounter)
        evictIfNeeded()
    }

    private func evictIfNeeded() {
        func totalBytes() -> Int {
            cache.values.reduce(0) { sum, entry in
                sum + entry.image.frames.reduce(0) { $0 + $1.pixels.count }
            }
        }

        while cache.count > maxCachedImages || (cache.count > 1 && totalBytes() > maxCacheBytes) {
            guard let oldest = cache.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key else {
                break
            }
            cache.removeValue(forKey: oldest)
        }
    }

    /// Lists sibling supported image URLs in the same folder without blocking on heavy network stats.
    public static func listSiblingImages(
        for fileURL: URL,
        sortBy: FolderSortField = .name,
        ascending: Bool = true
    ) async -> (urls: [URL], currentIndex: Int, isLocal: Bool) {
        await Task.detached(priority: .userInitiated) {
            let standardized = fileURL.standardizedFileURL
            let folderURL = standardized.deletingLastPathComponent()
            let isLocal = (try? standardized.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) ?? false

            // Request only the minimal resource key needed to minimize round-trips on SMB/NFS shares
            var keys: [URLResourceKey] = [.isDirectoryKey]
            switch sortBy {
            case .name: break
            case .dateModified: keys.append(.contentModificationDateKey)
            case .dateCreated: keys.append(.creationDateKey)
            case .fileSize: keys.append(.fileSizeKey)
            }

            let contents: [URL]
            do {
                contents = try FileManager.default.contentsOfDirectory(
                    at: folderURL,
                    includingPropertiesForKeys: keys,
                    options: [.skipsHiddenFiles]
                )
            } catch {
                return ([standardized], 0, isLocal)
            }

            struct SortItem {
                let url: URL
                let name: String
                let date: Date
                let size: Int
            }

            var items: [SortItem] = []
            items.reserveCapacity(contents.count)

            for url in contents {
                guard SupportedImageTypes.isSupported(url: url) else { continue }
                let vals = try? url.resourceValues(forKeys: Set(keys))
                if vals?.isDirectory == true { continue }

                let stdURL = url.standardizedFileURL
                let dateVal: Date
                switch sortBy {
                case .dateModified: dateVal = vals?.contentModificationDate ?? .distantPast
                case .dateCreated: dateVal = vals?.creationDate ?? .distantPast
                case .name, .fileSize: dateVal = .distantPast
                }
                let sizeVal = (sortBy == .fileSize) ? (vals?.fileSize ?? 0) : 0

                items.append(SortItem(url: stdURL, name: stdURL.lastPathComponent, date: dateVal, size: sizeVal))
            }

            if !items.contains(where: { $0.url == standardized }) {
                let vals = try? standardized.resourceValues(forKeys: Set(keys))
                let dateVal: Date
                switch sortBy {
                case .dateModified: dateVal = vals?.contentModificationDate ?? .distantPast
                case .dateCreated: dateVal = vals?.creationDate ?? .distantPast
                case .name, .fileSize: dateVal = .distantPast
                }
                let sizeVal = (sortBy == .fileSize) ? (vals?.fileSize ?? 0) : 0
                items.append(SortItem(url: standardized, name: standardized.lastPathComponent, date: dateVal, size: sizeVal))
            }

            items.sort { lhs, rhs in
                let primaryOrdered: ComparisonResult
                switch sortBy {
                case .name:
                    primaryOrdered = lhs.name.localizedStandardCompare(rhs.name)
                case .dateModified, .dateCreated:
                    if lhs.date < rhs.date { primaryOrdered = .orderedAscending }
                    else if lhs.date > rhs.date { primaryOrdered = .orderedDescending }
                    else { primaryOrdered = lhs.name.localizedStandardCompare(rhs.name) }
                case .fileSize:
                    if lhs.size < rhs.size { primaryOrdered = .orderedAscending }
                    else if lhs.size > rhs.size { primaryOrdered = .orderedDescending }
                    else { primaryOrdered = lhs.name.localizedStandardCompare(rhs.name) }
                }
                return ascending ? (primaryOrdered == .orderedAscending) : (primaryOrdered == .orderedDescending)
            }

            let urls = items.map(\.url)
            let idx = urls.firstIndex(of: standardized) ?? 0
            return (urls, idx, isLocal)
        }.value
    }

    // MARK: - Decoding (Background Thread)

    private static func decodeFromDisk(url: URL) throws -> LoadedImage {
        let isLocal = (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) ?? false

        // Avoid mmap on remote shares (SMB/NFS/WebDAV) to prevent SIGBUS on transient disconnects.
        let data: Data
        do {
            data = try Data(contentsOf: url, options: isLocal ? [.mappedIfSafe] : [])
        } catch {
            throw ImageLoadError.unreadableFile(url)
        }

        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            throw ImageLoadError.unsupportedOrCorrupt(url)
        }

        let frameCount = CGImageSourceGetCount(source)
        guard frameCount > 0 else {
            throw ImageLoadError.unsupportedOrCorrupt(url)
        }

        let formatName = Self.readableFormatName(from: CGImageSourceGetType(source) as String?, url: url)

        // Cap animated frames to keep memory bounded on huge GIFs/WebPs
        let maxAnimatedFrames = 240
        let targetFrameCount = min(frameCount, maxAnimatedFrames)

        var decodedFrames: [DecodedFrame] = []
        decodedFrames.reserveCapacity(targetFrameCount)

        let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let extendedLinearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
        var imageIsHDR = false

        for index in 0..<targetFrameCount {
            if Task.isCancelled {
                throw CancellationError()
            }

            let hasGainMap = (CGImageSourceCopyAuxiliaryDataInfoAtIndex(
                source,
                index,
                kCGImageAuxiliaryDataTypeHDRGainMap
            ) != nil)

            var decodeOptions: [CFString: Any] = [
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceShouldAllowFloat: true
            ]
            if targetFrameCount == 1 {
                decodeOptions[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToHDR
            }

            guard let cgImage = CGImageSourceCreateImageAtIndex(source, index, decodeOptions as CFDictionary) else {
                if index == 0 {
                    throw ImageLoadError.decodeFailed(url)
                }
                break
            }

            let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            let orientationRaw = (props?[kCGImagePropertyOrientation] as? UInt32) ?? 1
            let duration = targetFrameCount > 1 ? Self.frameDuration(from: props) : 0.0

            let frameIsHDR = (targetFrameCount == 1) && Self.isHDRImage(cgImage, hasGainMap: hasGainMap)
            let frame: DecodedFrame?
            if frameIsHDR, let hdrSpace = extendedLinearP3,
               let hdrFrame = Self.renderToExtendedLinearP3RGBA16F(
                   cgImage: cgImage,
                   orientation: orientationRaw,
                   duration: duration,
                   colorSpace: hdrSpace
               ) {
                frame = hdrFrame
                imageIsHDR = true
            } else {
                frame = Self.renderToDisplayP3RGBA8(
                    cgImage: cgImage,
                    orientation: orientationRaw,
                    duration: duration,
                    colorSpace: displayP3
                )
            }

            guard let frame else {
                if index == 0 {
                    throw ImageLoadError.decodeFailed(url)
                }
                break
            }

            decodedFrames.append(frame)

            // Guard memory for very large animated images (stop decoding more frames past 256 MB)
            if targetFrameCount > 1 {
                let totalBytes = decodedFrames.reduce(0) { $0 + $1.pixels.count }
                if totalBytes > 256 * 1024 * 1024 {
                    break
                }
            }
        }

        guard let first = decodedFrames.first else {
            throw ImageLoadError.decodeFailed(url)
        }

        return LoadedImage(
            url: url,
            width: first.width,
            height: first.height,
            frames: decodedFrames,
            fileSizeBytes: Int64(data.count),
            formatName: formatName,
            isLocalVolume: isLocal,
            isHDR: imageIsHDR
        )
    }

    private static func isHDRImage(_ cgImage: CGImage, hasGainMap: Bool) -> Bool {
        if hasGainMap { return true }
        if #available(macOS 15.0, *), cgImage.shouldToneMap { return true }
        if let cs = cgImage.colorSpace {
            if CGColorSpaceUsesITUR_2100TF(cs) || CGColorSpaceUsesExtendedRange(cs) {
                return true
            }
        }
        return false
    }

    /// Renders an HDR CGImage into premultiplied 16-bit half-float Extended Linear Display P3 (matches MTLPixelFormat.rgba16Float).
    private static func renderToExtendedLinearP3RGBA16F(
        cgImage: CGImage,
        orientation: UInt32,
        duration: TimeInterval,
        colorSpace: CGColorSpace
    ) -> DecodedFrame? {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0 else { return nil }

        let swapsAxes = (orientation >= 5 && orientation <= 8)
        let outW = swapsAxes ? srcH : srcW
        let outH = swapsAxes ? srcW : srcH

        // 8 bytes per pixel (4 × Float16), 64-byte row alignment
        let rawRowBytes = outW * 8
        let bytesPerRow = (rawRowBytes + 63) & ~63
        var data = Data(count: bytesPerRow * outH)

        let bitmapInfo =
            CGBitmapInfo.floatComponents.rawValue |
            CGBitmapInfo.byteOrder16Little.rawValue |
            CGImageAlphaInfo.premultipliedLast.rawValue

        let success: Bool = data.withUnsafeMutableBytes { rawBuf in
            guard let baseAddress = rawBuf.baseAddress else { return false }
            guard let ctx = CGContext(
                data: baseAddress,
                width: outW,
                height: outH,
                bitsPerComponent: 16,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }

            ctx.interpolationQuality = .none
            let transform = Self.exifTransform(orientation: orientation, width: CGFloat(outW), height: CGFloat(outH))
            ctx.concatenate(transform)
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
            return true
        }

        guard success else { return nil }
        return DecodedFrame(
            pixels: data,
            width: outW,
            height: outH,
            bytesPerRow: bytesPerRow,
            duration: duration,
            pixelFormat: .rgba16Float
        )
    }

    /// Renders a CGImage into premultiplied RGBA8 Display P3 with EXIF orientation applied.
    private static func renderToDisplayP3RGBA8(
        cgImage: CGImage,
        orientation: UInt32,
        duration: TimeInterval,
        colorSpace: CGColorSpace
    ) -> DecodedFrame? {
        let srcW = cgImage.width
        let srcH = cgImage.height
        guard srcW > 0, srcH > 0 else { return nil }

        // Orientations 5..8 swap width and height
        let swapsAxes = (orientation >= 5 && orientation <= 8)
        let outW = swapsAxes ? srcH : srcW
        let outH = swapsAxes ? srcW : srcH

        // Align row stride to 64 bytes for optimal Apple Silicon Metal texture upload
        let rawRowBytes = outW * 4
        let bytesPerRow = (rawRowBytes + 63) & ~63
        var data = Data(count: bytesPerRow * outH)

        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        let success: Bool = data.withUnsafeMutableBytes { rawBuf in
            guard let baseAddress = rawBuf.baseAddress else { return false }
            guard let ctx = CGContext(
                data: baseAddress,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }

            ctx.interpolationQuality = .none
            let transform = Self.exifTransform(orientation: orientation, width: CGFloat(outW), height: CGFloat(outH))
            ctx.concatenate(transform)
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: srcW, height: srcH))
            return true
        }

        guard success else { return nil }
        return DecodedFrame(
            pixels: data,
            width: outW,
            height: outH,
            bytesPerRow: bytesPerRow,
            duration: duration
        )
    }

    private static func exifTransform(orientation: UInt32, width: CGFloat, height: CGFloat) -> CGAffineTransform {
        var t = CGAffineTransform.identity
        switch orientation {
        case 2: // Flip horizontal
            t = t.translatedBy(x: width, y: 0).scaledBy(x: -1, y: 1)
        case 3: // Rotate 180
            t = t.translatedBy(x: width, y: height).rotated(by: .pi)
        case 4: // Flip vertical
            t = t.translatedBy(x: 0, y: height).scaledBy(x: 1, y: -1)
        case 5: // Transpose
            t = t.translatedBy(x: width, y: height).rotated(by: .pi / 2).scaledBy(x: -1, y: 1)
        case 6: // Rotate 90 CW (in CGContext bottom-left coords -> -90 deg)
            t = t.translatedBy(x: 0, y: height).rotated(by: -.pi / 2)
        case 7: // Transverse
            t = t.rotated(by: -.pi / 2).scaledBy(x: -1, y: 1)
        case 8: // Rotate 90 CCW (in CGContext bottom-left coords -> +90 deg)
            t = t.translatedBy(x: width, y: 0).rotated(by: .pi / 2)
        default:
            break
        }
        return t
    }

    private static func frameDuration(from props: [CFString: Any]?) -> TimeInterval {
        guard let props else { return 0.1 }

        if let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
            if let unclamped = gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double, unclamped > 0 {
                return unclamped < 0.011 ? 0.1 : unclamped
            }
            if let delay = gif[kCGImagePropertyGIFDelayTime] as? Double, delay > 0 {
                return delay < 0.011 ? 0.1 : delay
            }
        }
        if let webp = props[kCGImagePropertyWebPDictionary] as? [CFString: Any] {
            if let unclamped = webp[kCGImagePropertyWebPUnclampedDelayTime] as? Double, unclamped > 0 {
                return unclamped < 0.011 ? 0.1 : unclamped
            }
            if let delay = webp[kCGImagePropertyWebPDelayTime] as? Double, delay > 0 {
                return delay < 0.011 ? 0.1 : delay
            }
        }
        if let png = props[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
            if let unclamped = png[kCGImagePropertyAPNGUnclampedDelayTime] as? Double, unclamped > 0 {
                return unclamped < 0.011 ? 0.1 : unclamped
            }
            if let delay = png[kCGImagePropertyAPNGDelayTime] as? Double, delay > 0 {
                return delay < 0.011 ? 0.1 : delay
            }
        }
        return 0.1
    }

    private static func readableFormatName(from uti: String?, url: URL) -> String {
        switch uti {
        case "public.jpeg": return "JPEG"
        case "public.png": return "PNG"
        case "public.heic": return "HEIC"
        case "public.heif": return "HEIF"
        case "com.compuserve.gif": return "GIF"
        case "org.webmproject.webp": return "WebP"
        case "public.avif": return "AVIF"
        case "public.tiff": return "TIFF"
        case "com.microsoft.bmp": return "BMP"
        case "com.microsoft.ico": return "ICO"
        case "public.jpeg-2000": return "JP2"
        default:
            return url.pathExtension.uppercased()
        }
    }
}
