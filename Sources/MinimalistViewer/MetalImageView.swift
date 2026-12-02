import AppKit
import Metal
import MetalFX
import MetalPerformanceShaders
import QuartzCore
import simd

private struct ShaderUniforms {
    var viewportSize: SIMD2<Float>
    var imageSize: SIMD2<Float>
    var panOffset: SIMD2<Float>
    var scale: Float
    var filterMode: Int32
    var neuralBlend: Float
    var neuralScaleFactor: Float
    var rotationQuarterTurns: Int32
    var flipMask: Int32 // bit 0 = horizontal (mirror), bit 1 = vertical
    var backgroundColor: SIMD4<Float>
}

@MainActor
public final class MetalImageView: NSView {
    public var onZoomChanged: ((Double) -> Void)?
    public var onUserZoomInteraction: (() -> Void)?
    public var onFileDropped: ((URL) -> Void)?
    public var onMouseMovedInView: ((NSPoint) -> Void)?
    public var onNeuralEnhancingChanged: ((Bool) -> Void)?

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let sdrPipelineState: MTLRenderPipelineState
    private let hdrPipelineState: MTLRenderPipelineState
    private let linearMipSampler: MTLSamplerState
    private let metalLayer: CAMetalLayer

    private var frameTextures: [MTLTexture] = []
    private var frameDurations: [TimeInterval] = []
    private var currentFrameIndex: Int = 0
    private var frameElapsed: TimeInterval = 0
    private var lastDisplayLinkTimestamp: CFTimeInterval = 0
    private var displayLink: CADisplayLink?

    // Cached MetalFX Spatial Scaler state
    private var metalFXScaler: MTLFXSpatialScaler?
    private var metalFXOutputTexture: MTLTexture?
    private var metalFXOutputSRGBView: MTLTexture?
    private var metalFXInputWidth: Int = 0
    private var metalFXInputHeight: Int = 0
    private var metalFXOutputWidth: Int = 0
    private var metalFXOutputHeight: Int = 0
    private var metalFXIsHDR: Bool = false
    private var metalFXLastSourceTexture: ObjectIdentifier?

    // Cached MPS Lanczos downscaler state (16-bit linear float)
    private let mpsLanczosScaler: MPSImageLanczosScale
    private var mpsOutputTexture: MTLTexture?
    private var mpsOutputWidth: Int = 0
    private var mpsOutputHeight: Int = 0
    private var mpsLastSourceTexture: ObjectIdentifier?

    // Async Core ML Neural Engine super-resolution state
    private var currentLoadedImage: LoadedImage?
    private var neuralTexture: MTLTexture?
    private var neuralScaleFactor: CGFloat = 1.0
    private var neuralTask: Task<Void, Never>?

    public private(set) var imageSize: CGSize = .zero
    public private(set) var rotationQuarterTurns: Int = 0 // 0, 1 (90° CW), 2 (180°), 3 (270° CW)
    public private(set) var isFlippedHorizontal: Bool = false
    public private(set) var isFlippedVertical: Bool = false
    public private(set) var scale: CGFloat = 1.0 {
        didSet {
            onZoomChanged?(Double(scale))
        }
    }
    private var panOffset: CGPoint = .zero // physical pixels, +X right, +Y down
    private var isAtCustomZoom: Bool = false

    // Mouse click vs drag state
    private var mouseDownPoint: NSPoint = .zero
    private var lastDragPoint: NSPoint = .zero
    private var didDrag: Bool = false
    private let dragThreshold: CGFloat = 4.0

    // Pinch gesture state
    private var pinchBaseScale: CGFloat = 1.0

    public var upscaleSmallImages: Bool = true {
        didSet {
            if !isAtCustomZoom {
                resetToDefaultFit()
            }
        }
    }

    public var upscaleFilter: UpscaleFilter = .lanczos3 {
        didSet {
            if upscaleFilter == .neuralEngine {
                maybeStartNeuralUpscale()
            } else {
                neuralTask?.cancel()
                neuralTask = nil
                onNeuralEnhancingChanged?(false)
            }
            renderNow()
        }
    }

    public var neuralStrength: Float = 0.6 {
        didSet {
            if upscaleFilter == .neuralEngine {
                renderNow()
            }
        }
    }

    public var downscaleFilter: DownscaleFilter = .lanczosMPS {
        didSet {
            if downscaleFilter != .lanczosMPS {
                invalidateMPSCache()
            }
            renderNow()
        }
    }

    /// When true, temporarily renders with the standard baseline (Lanczos-3 upscale / Hardware Mipmaps downscale)
    /// without clearing cached Neural, MetalFX, or MPS GPU textures so A/B toggling is instant (0 ms).
    public var isComparingBaseline: Bool = false {
        didSet {
            renderNow()
        }
    }

    public var enableHDR: Bool = true {
        didSet {
            updateLayerColorMode()
            renderNow()
        }
    }

    public var canvasBackground: CanvasBackground = .black {
        didSet {
            renderNow()
        }
    }

    private var currentImageIsHDR: Bool = false
    private var useHDRLayer: Bool { enableHDR && currentImageIsHDR }

    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { true }

    public override init(frame frameRect: NSRect) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            fatalError("Metal is required and unavailable on this Mac.")
        }
        self.device = device
        self.commandQueue = queue
        self.mpsLanczosScaler = MPSImageLanczosScale(device: device)

        let layer = CAMetalLayer()
        layer.device = device
        layer.pixelFormat = .bgra8Unorm_srgb
        layer.framebufferOnly = true
        layer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        layer.presentsWithTransaction = false
        layer.contentsGravity = .resize
        self.metalLayer = layer

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: Self.metalShaderSource, options: nil)
        } catch {
            fatalError("Failed to compile Metal shaders: \(error)")
        }

        let sdrPipeDesc = MTLRenderPipelineDescriptor()
        sdrPipeDesc.vertexFunction = library.makeFunction(name: "fullscreenVertex")
        sdrPipeDesc.fragmentFunction = library.makeFunction(name: "imageFragment")
        sdrPipeDesc.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb

        let hdrPipeDesc = MTLRenderPipelineDescriptor()
        hdrPipeDesc.vertexFunction = library.makeFunction(name: "fullscreenVertex")
        hdrPipeDesc.fragmentFunction = library.makeFunction(name: "imageFragment")
        hdrPipeDesc.colorAttachments[0].pixelFormat = .rgba16Float

        do {
            self.sdrPipelineState = try device.makeRenderPipelineState(descriptor: sdrPipeDesc)
            self.hdrPipelineState = try device.makeRenderPipelineState(descriptor: hdrPipeDesc)
        } catch {
            fatalError("Failed to create Metal pipeline states: \(error)")
        }

        let samplerDesc = MTLSamplerDescriptor()
        samplerDesc.minFilter = .linear
        samplerDesc.magFilter = .linear
        samplerDesc.mipFilter = .linear
        samplerDesc.sAddressMode = .clampToEdge
        samplerDesc.tAddressMode = .clampToEdge
        samplerDesc.maxAnisotropy = 8
        guard let sampler = device.makeSamplerState(descriptor: samplerDesc) else {
            fatalError("Failed to create Metal sampler state.")
        }
        self.linearMipSampler = sampler

        super.init(frame: frameRect)

        self.wantsLayer = true
        self.layer = metalLayer
        self.registerForDraggedTypes([.fileURL])

        let trackingArea = NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        self.addTrackingArea(trackingArea)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            stopAnimation()
        }
    }

    // MARK: - Layout & Backing Scale

    public override func layout() {
        super.layout()
        updateDrawableSize()
        if !isAtCustomZoom {
            applyDefaultFit(render: false)
        } else {
            clampPan()
        }
        renderNow()
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
        if !isAtCustomZoom {
            applyDefaultFit(render: false)
        } else {
            clampPan()
        }
        renderNow()
    }

    private var backingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1.0
    }

    private func updateDrawableSize() {
        let s = backingScale
        metalLayer.contentsScale = s
        let w = max(1, Int((bounds.width * s).rounded()))
        let h = max(1, Int((bounds.height * s).rounded()))
        if Int(metalLayer.drawableSize.width) != w || Int(metalLayer.drawableSize.height) != h {
            metalLayer.drawableSize = CGSize(width: w, height: h)
        }
    }

    // MARK: - Image Upload & Animation

    public func display(image: LoadedImage) {
        stopAnimation()
        isComparingBaseline = false
        rotationQuarterTurns = 0
        isFlippedHorizontal = false
        isFlippedVertical = false
        invalidateMetalFXCache()
        invalidateMPSCache()
        invalidateNeuralCache()
        currentLoadedImage = image
        currentImageIsHDR = image.isHDR
        updateLayerColorMode()
        frameTextures.removeAll(keepingCapacity: true)
        frameDurations.removeAll(keepingCapacity: true)
        currentFrameIndex = 0
        frameElapsed = 0

        self.imageSize = CGSize(width: image.width, height: image.height)

        guard let cmdBuf = commandQueue.makeCommandBuffer() else { return }
        var needsBlit = false
        let blitEncoder = cmdBuf.makeBlitCommandEncoder()

        for frame in image.frames {
            let mtlFormat: MTLPixelFormat = (frame.pixelFormat == .rgba16Float) ? .rgba16Float : .rgba8Unorm_srgb
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: mtlFormat,
                width: frame.width,
                height: frame.height,
                mipmapped: true
            )
            desc.usage = (mtlFormat == .rgba8Unorm_srgb) ? [.shaderRead, .pixelFormatView] : [.shaderRead]
            desc.storageMode = .shared

            guard let tex = device.makeTexture(descriptor: desc) else { continue }
            frame.pixels.withUnsafeBytes { rawBuf in
                if let ptr = rawBuf.baseAddress {
                    tex.replace(
                        region: MTLRegionMake2D(0, 0, frame.width, frame.height),
                        mipmapLevel: 0,
                        withBytes: ptr,
                        bytesPerRow: frame.bytesPerRow
                    )
                }
            }
            if tex.mipmapLevelCount > 1 {
                blitEncoder?.generateMipmaps(for: tex)
                needsBlit = true
            }
            frameTextures.append(tex)
            frameDurations.append(frame.duration)
        }

        blitEncoder?.endEncoding()
        if needsBlit {
            cmdBuf.commit()
        }

        updateDrawableSize()
        resetToDefaultFit()

        if frameTextures.count > 1 {
            startAnimation()
        } else if upscaleFilter == .neuralEngine {
            maybeStartNeuralUpscale()
        }
    }

    public func clearImage() {
        stopAnimation()
        invalidateMetalFXCache()
        invalidateMPSCache()
        invalidateNeuralCache()
        currentLoadedImage = nil
        currentImageIsHDR = false
        updateLayerColorMode()
        frameTextures.removeAll()
        frameDurations.removeAll()
        imageSize = .zero
        renderNow()
    }

    private func updateLayerColorMode() {
        if useHDRLayer {
            if metalLayer.pixelFormat != .rgba16Float {
                metalLayer.pixelFormat = .rgba16Float
                metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            }
            metalLayer.wantsExtendedDynamicRangeContent = true
        } else {
            if metalLayer.pixelFormat != .bgra8Unorm_srgb {
                metalLayer.pixelFormat = .bgra8Unorm_srgb
                metalLayer.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
            }
            metalLayer.wantsExtendedDynamicRangeContent = false
        }
    }

    private func invalidateNeuralCache() {
        neuralTask?.cancel()
        neuralTask = nil
        neuralTexture = nil
        neuralScaleFactor = 1.0
        onNeuralEnhancingChanged?(false)
    }

    public func refreshNeuralUpscaleIfNeeded() {
        invalidateNeuralCache()
        maybeStartNeuralUpscale()
        renderNow()
    }

    private func maybeStartNeuralUpscale() {
        guard upscaleFilter == .neuralEngine,
              neuralTexture == nil,
              neuralTask == nil,
              scale > 1.01,
              let image = currentLoadedImage,
              !image.isAnimated,
              !image.isHDR,
              let firstFrame = image.frames.first,
              image.width * image.height <= 1920 * 1080,
              let modelURL = CoreMLModelManager.shared.activeModelURL else {
            return
        }

        let targetImageURL = image.url
        neuralTask = Task { [weak self] in
            // Fast path: check LRU cache before showing any Enhancing indicator
            if let cached = await CoreMLUpscaler.shared.cachedResult(for: targetImageURL, modelURL: modelURL) {
                guard let self, !Task.isCancelled, self.currentLoadedImage?.url == targetImageURL else {
                    return
                }
                self.uploadNeuralTexture(from: cached, originalWidth: image.width)
                self.neuralTask = nil
                return
            }

            self?.onNeuralEnhancingChanged?(true)
            defer {
                self?.onNeuralEnhancingChanged?(false)
            }

            do {
                let upscaled = try await CoreMLUpscaler.shared.upscale(
                    frame: firstFrame,
                    imageURL: targetImageURL,
                    modelURL: modelURL
                )
                guard let self, !Task.isCancelled, self.currentLoadedImage?.url == targetImageURL else {
                    return
                }
                self.uploadNeuralTexture(from: upscaled, originalWidth: image.width)
            } catch {
                // Gracefully remain on Lanczos-3 fallback if cancelled or model fails
            }
            if let self {
                self.neuralTask = nil
            }
        }
    }

    private func uploadNeuralTexture(from frame: DecodedFrame, originalWidth: Int) {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb,
            width: frame.width,
            height: frame.height,
            mipmapped: true
        )
        desc.usage = [.shaderRead]
        desc.storageMode = .shared

        guard let tex = device.makeTexture(descriptor: desc),
              let cmdBuf = commandQueue.makeCommandBuffer() else {
            return
        }

        frame.pixels.withUnsafeBytes { rawBuf in
            if let ptr = rawBuf.baseAddress {
                tex.replace(
                    region: MTLRegionMake2D(0, 0, frame.width, frame.height),
                    mipmapLevel: 0,
                    withBytes: ptr,
                    bytesPerRow: frame.bytesPerRow
                )
            }
        }

        if tex.mipmapLevelCount > 1, let blit = cmdBuf.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: tex)
            blit.endEncoding()
            cmdBuf.commit()
        }

        self.neuralTexture = tex
        self.neuralScaleFactor = CGFloat(frame.width) / CGFloat(max(1, originalWidth))
        renderNow()
    }

    private func invalidateMPSCache() {
        mpsOutputTexture = nil
        mpsOutputWidth = 0
        mpsOutputHeight = 0
        mpsLastSourceTexture = nil
    }

    /// Runs or reuses Apple's MPSImageLanczosScale in 16-bit linear float when downscaling.
    private func resolveMPSDownscaleTexture(
        for sourceTexture: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) -> (texture: MTLTexture, effectiveScale: CGFloat)? {
        guard downscaleFilter == .lanczosMPS, scale < 0.999 else {
            return nil
        }

        let inW = sourceTexture.width
        let inH = sourceTexture.height
        guard inW > 0, inH > 0 else { return nil }

        let outW = Int((CGFloat(inW) * scale).rounded())
        let outH = Int((CGFloat(inH) * scale).rounded())
        let maxDim = min(8192, max(4096, Int(max(metalLayer.drawableSize.width, metalLayer.drawableSize.height))))

        guard outW >= 16, outH >= 16, outW < inW, outH < inH, outW <= maxDim, outH <= maxDim else {
            return nil
        }

        if mpsOutputTexture == nil || mpsOutputWidth != outW || mpsOutputHeight != outH {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: outW,
                height: outH,
                mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite]
            desc.storageMode = .private

            guard let destTex = device.makeTexture(descriptor: desc) else {
                return nil
            }
            mpsOutputTexture = destTex
            mpsOutputWidth = outW
            mpsOutputHeight = outH
            mpsLastSourceTexture = nil
        }

        guard let destTex = mpsOutputTexture else { return nil }

        let sourceID = ObjectIdentifier(sourceTexture)
        if mpsLastSourceTexture != sourceID {
            mpsLanczosScaler.encode(
                commandBuffer: commandBuffer,
                sourceTexture: sourceTexture,
                destinationTexture: destTex
            )
            mpsLastSourceTexture = sourceID
        }

        let effectiveScale = scale * (CGFloat(inW) / CGFloat(outW))
        return (destTex, effectiveScale)
    }

    private func invalidateMetalFXCache() {
        metalFXScaler = nil
        metalFXOutputTexture = nil
        metalFXOutputSRGBView = nil
        metalFXInputWidth = 0
        metalFXInputHeight = 0
        metalFXOutputWidth = 0
        metalFXOutputHeight = 0
        metalFXLastSourceTexture = nil
    }

    /// Runs or reuses the GPU MetalFX Spatial Scaler when upscaling is active.
    private func resolveMetalFXTexture(
        for sourceTexture: MTLTexture,
        commandBuffer: MTLCommandBuffer
    ) -> (texture: MTLTexture, effectiveScale: CGFloat)? {
        guard upscaleFilter == .metalFX,
              scale > 1.001,
              MTLFXSpatialScalerDescriptor.supportsDevice(device) else {
            return nil
        }

        let inW = sourceTexture.width
        let inH = sourceTexture.height
        guard inW > 0, inH > 0 else { return nil }

        let maxDim = min(8192, max(4096, Int(max(metalLayer.drawableSize.width, metalLayer.drawableSize.height))))
        let maxScaleByDim = min(CGFloat(maxDim) / CGFloat(inW), CGFloat(maxDim) / CGFloat(inH))
        let mfxScale = min(scale, 4.0, maxScaleByDim)

        let outW = Int((CGFloat(inW) * mfxScale).rounded())
        let outH = Int((CGFloat(inH) * mfxScale).rounded())
        guard outW > inW, outH > inH else { return nil }

        let isHDRSource = (sourceTexture.pixelFormat == .rgba16Float)

        if metalFXScaler == nil ||
            metalFXInputWidth != inW ||
            metalFXInputHeight != inH ||
            metalFXOutputWidth != outW ||
            metalFXOutputHeight != outH ||
            metalFXIsHDR != isHDRSource {
            let desc = MTLFXSpatialScalerDescriptor()
            desc.inputWidth = inW
            desc.inputHeight = inH
            desc.outputWidth = outW
            desc.outputHeight = outH
            if isHDRSource {
                desc.colorTextureFormat = .rgba16Float
                desc.outputTextureFormat = .rgba16Float
                desc.colorProcessingMode = .hdr
            } else {
                desc.colorTextureFormat = .rgba8Unorm
                desc.outputTextureFormat = .rgba8Unorm
                desc.colorProcessingMode = .perceptual
            }

            guard let scaler = desc.makeSpatialScaler(device: device) else {
                return nil
            }

            let outFormat: MTLPixelFormat = isHDRSource ? .rgba16Float : .rgba8Unorm
            let outDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: outFormat,
                width: outW,
                height: outH,
                mipmapped: false
            )
            outDesc.usage = isHDRSource
                ? [.shaderRead, .shaderWrite, .renderTarget]
                : [.shaderRead, .shaderWrite, .renderTarget, .pixelFormatView]
            outDesc.storageMode = .private

            guard let outTex = device.makeTexture(descriptor: outDesc) else {
                return nil
            }
            let sampleTex: MTLTexture
            if isHDRSource {
                sampleTex = outTex
            } else {
                guard let srgbView = outTex.makeTextureView(pixelFormat: .rgba8Unorm_srgb) else {
                    return nil
                }
                sampleTex = srgbView
            }

            metalFXScaler = scaler
            metalFXOutputTexture = outTex
            metalFXOutputSRGBView = sampleTex
            metalFXInputWidth = inW
            metalFXInputHeight = inH
            metalFXOutputWidth = outW
            metalFXOutputHeight = outH
            metalFXIsHDR = isHDRSource
            metalFXLastSourceTexture = nil
        }

        guard let scaler = metalFXScaler,
              let outTex = metalFXOutputTexture,
              let sampleTex = metalFXOutputSRGBView else {
            return nil
        }

        let sourceID = ObjectIdentifier(sourceTexture)
        if metalFXLastSourceTexture != sourceID {
            let inputTex: MTLTexture
            if isHDRSource {
                inputTex = sourceTexture
            } else {
                guard let inputView = sourceTexture.makeTextureView(
                    pixelFormat: .rgba8Unorm,
                    textureType: .type2D,
                    levels: 0..<1,
                    slices: 0..<1
                ) else {
                    return nil
                }
                inputTex = inputView
            }
            scaler.colorTexture = inputTex
            scaler.outputTexture = outTex
            scaler.inputContentWidth = inW
            scaler.inputContentHeight = inH
            scaler.encode(commandBuffer: commandBuffer)
            metalFXLastSourceTexture = sourceID
        }

        let effectiveScale = scale * (CGFloat(inW) / CGFloat(outW))
        return (sampleTex, effectiveScale)
    }

    private func startAnimation() {
        stopAnimation()
        lastDisplayLinkTimestamp = 0
        let link = self.displayLink(target: self, selector: #selector(animationTick(_:)))
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    private func stopAnimation() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func animationTick(_ link: CADisplayLink) {
        guard frameTextures.count > 1 else {
            stopAnimation()
            return
        }
        let now = link.timestamp
        if lastDisplayLinkTimestamp == 0 {
            lastDisplayLinkTimestamp = now
            return
        }
        let dt = min(now - lastDisplayLinkTimestamp, 0.25)
        lastDisplayLinkTimestamp = now
        frameElapsed += dt

        let currentDuration = max(0.016, frameDurations[currentFrameIndex])
        if frameElapsed >= currentDuration {
            frameElapsed -= currentDuration
            currentFrameIndex = (currentFrameIndex + 1) % frameTextures.count
            renderNow()
        }
    }

    // MARK: - Zoom, Pan & Rotation Controls

    public var orientedImageSize: CGSize {
        if rotationQuarterTurns % 2 == 1 {
            return CGSize(width: imageSize.height, height: imageSize.width)
        }
        return imageSize
    }

    public func rotate(quarterTurnsDelta: Int) {
        guard imageSize.width > 0, imageSize.height > 0 else { return }
        rotationQuarterTurns = (rotationQuarterTurns + quarterTurnsDelta % 4 + 4) % 4
        if !isAtCustomZoom {
            applyDefaultFit(render: true)
        } else {
            clampPan()
            renderNow()
        }
    }

    public func toggleFlipHorizontal() {
        guard imageSize.width > 0, imageSize.height > 0 else { return }
        isFlippedHorizontal.toggle()
        renderNow()
    }

    public func toggleFlipVertical() {
        guard imageSize.width > 0, imageSize.height > 0 else { return }
        isFlippedVertical.toggle()
        renderNow()
    }

    public var fitScale: CGFloat {
        let oriented = orientedImageSize
        guard oriented.width > 0, oriented.height > 0 else { return 1.0 }
        let vw = max(1, metalLayer.drawableSize.width)
        let vh = max(1, metalLayer.drawableSize.height)
        return min(vw / oriented.width, vh / oriented.height)
    }

    public var defaultScale: CGFloat {
        let fit = fitScale
        return upscaleSmallImages ? fit : min(fit, 1.0)
    }

    public func resetToDefaultFit() {
        isAtCustomZoom = false
        applyDefaultFit(render: true)
    }

    private func applyDefaultFit(render: Bool) {
        scale = defaultScale
        panOffset = .zero
        if render {
            renderNow()
        }
    }

    public func setActualSize(anchoredAt viewPoint: NSPoint? = nil) {
        let anchor = viewPoint ?? NSPoint(x: bounds.midX, y: bounds.midY)
        zoom(to: 1.0, anchoredAt: anchor)
        isAtCustomZoom = abs(scale - defaultScale) > 0.001
    }

    public func toggleActualSize(anchoredAt viewPoint: NSPoint) {
        let isCurrentlyActualSize = abs(scale - 1.0) < 0.005
        if isCurrentlyActualSize {
            if abs(fitScale - 1.0) > 0.005 {
                // Toggle back to fit (or upscale-to-fit for small images)
                scale = fitScale
                panOffset = .zero
                isAtCustomZoom = abs(scale - defaultScale) > 0.001
                renderNow()
            }
        } else {
            zoom(to: 1.0, anchoredAt: viewPoint)
            isAtCustomZoom = true
        }
    }

    public func zoomBy(factor: CGFloat, anchoredAt viewPoint: NSPoint? = nil) {
        let anchor = viewPoint ?? NSPoint(x: bounds.midX, y: bounds.midY)
        zoom(to: scale * factor, anchoredAt: anchor)
        isAtCustomZoom = true
    }

    private func zoom(to targetScale: CGFloat, anchoredAt viewPoint: NSPoint) {
        guard imageSize.width > 0, imageSize.height > 0 else { return }
        let minScale = min(fitScale * 0.25, 0.05)
        let maxScale: CGFloat = 32.0
        let newScale = min(max(targetScale, minScale), maxScale)
        guard newScale != scale else { return }

        let s = backingScale
        let vw = metalLayer.drawableSize.width
        let vh = metalLayer.drawableSize.height

        // Convert AppKit bottom-left view point to Metal top-left physical pixel coordinates
        let cursorX = viewPoint.x * s
        let cursorY = (bounds.height - viewPoint.y) * s

        let relX = cursorX - vw * 0.5 - panOffset.x
        let relY = cursorY - vh * 0.5 - panOffset.y
        let ratio = newScale / scale

        panOffset.x = cursorX - vw * 0.5 - relX * ratio
        panOffset.y = cursorY - vh * 0.5 - relY * ratio

        scale = newScale
        clampPan()
        renderNow()
    }

    private func clampPan() {
        let vw = metalLayer.drawableSize.width
        let vh = metalLayer.drawableSize.height
        let oriented = orientedImageSize
        let scaledW = oriented.width * scale
        let scaledH = oriented.height * scale

        if scaledW <= vw {
            panOffset.x = 0
        } else {
            let maxPanX = (scaledW - vw) * 0.5
            panOffset.x = min(max(panOffset.x, -maxPanX), maxPanX)
        }

        if scaledH <= vh {
            panOffset.y = 0
        } else {
            let maxPanY = (scaledH - vh) * 0.5
            panOffset.y = min(max(panOffset.y, -maxPanY), maxPanY)
        }
    }

    // MARK: - Mouse & Trackpad Input

    public override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        onMouseMovedInView?(pt)
    }

    public override func mouseDown(with event: NSEvent) {
        mouseDownPoint = convert(event.locationInWindow, from: nil)
        lastDragPoint = mouseDownPoint
        didDrag = false
    }

    public override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let totalDX = pt.x - mouseDownPoint.x
        let totalDY = pt.y - mouseDownPoint.y

        if !didDrag && hypot(totalDX, totalDY) >= dragThreshold {
            didDrag = true
            NSCursor.closedHand.push()
        }

        if didDrag {
            let s = backingScale
            let dx = (pt.x - lastDragPoint.x) * s
            let dy = -(pt.y - lastDragPoint.y) * s // AppKit Y is up; Metal Y is down
            panOffset.x += dx
            panOffset.y += dy
            clampPan()
            renderNow()
            lastDragPoint = pt
        }
    }

    public override func mouseUp(with event: NSEvent) {
        if didDrag {
            NSCursor.pop()
            didDrag = false
        } else {
            let pt = convert(event.locationInWindow, from: nil)
            onUserZoomInteraction?()
            toggleActualSize(anchoredAt: pt)
        }
    }

    public override func scrollWheel(with event: NSEvent) {
        guard imageSize.width > 0 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let settings = AppSettings.shared

        var delta = event.scrollingDeltaY
        if event.hasPreciseScrollingDeltas {
            // Trackpad / Magic Mouse fine deltas
            delta *= 0.012
        } else {
            // Discrete mouse scroll wheel steps
            delta *= 0.14
        }

        if settings.invertScrollZoom {
            delta = -delta
        }

        let sensitivity = settings.scrollZoomSensitivity
        let factor = exp(delta * sensitivity)
        guard factor.isFinite, abs(factor - 1.0) > 0.0001 else { return }

        onUserZoomInteraction?()
        zoom(to: scale * factor, anchoredAt: pt)
        isAtCustomZoom = true
    }

    public override func magnify(with event: NSEvent) {
        guard imageSize.width > 0 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if event.phase == .began {
            pinchBaseScale = scale
        }
        onUserZoomInteraction?()
        let factor = max(0.05, 1.0 + event.magnification)
        zoom(to: scale * factor, anchoredAt: pt)
        isAtCustomZoom = true
    }

    // MARK: - Drag and Drop

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL],
              urls.contains(where: { SupportedImageTypes.isSupported(url: $0) }) else {
            return []
        }
        return .copy
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL],
              let first = urls.first(where: { SupportedImageTypes.isSupported(url: $0) }) else {
            return false
        }
        onFileDropped?(first)
        return true
    }

    public var activeNeuralScaleFactor: CGFloat? {
        guard upscaleFilter == .neuralEngine, neuralTexture != nil else { return nil }
        return neuralScaleFactor
    }

    /// Renders the full processed image (active scaler, Neural Strength blend, rotation, and flip)
    /// offscreen on the Metal GPU into a Display P3 CGImage for lossless/high-quality export.
    public func renderProcessedCGImage(targetScale: CGFloat) -> CGImage? {
        guard currentFrameIndex < frameTextures.count else { return nil }
        let oriented = orientedImageSize
        guard oriented.width > 0, oriented.height > 0 else { return nil }

        let clampedScale = max(0.05, min(targetScale, 8.0))
        let outW = max(1, min(16384, Int((oriented.width * clampedScale).rounded())))
        let outH = max(1, min(16384, Int((oriented.height * clampedScale).rounded())))

        let outDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb,
            width: outW,
            height: outH,
            mipmapped: false
        )
        outDesc.usage = [.renderTarget, .shaderRead]
        outDesc.storageMode = .shared

        guard let outTex = device.makeTexture(descriptor: outDesc),
              let cmdBuf = commandQueue.makeCommandBuffer() else {
            return nil
        }

        let sourceTex = frameTextures[currentFrameIndex]
        var drawTexture: MTLTexture = sourceTex
        var blendNeuralTexture: MTLTexture?
        var drawImageSize = imageSize
        var drawScale = clampedScale
        var drawFilterMode: Int32 = (upscaleFilter == .metalFX || upscaleFilter == .neuralEngine) ? 0 : Int32(upscaleFilter.rawValue)
        var drawNeuralBlend: Float = 0.0
        var drawNeuralScale: Float = 1.0

        if isComparingBaseline {
            drawFilterMode = 0
        } else if clampedScale < 0.999 && downscaleFilter == .lanczosMPS {
            let mpsW = Int((CGFloat(sourceTex.width) * clampedScale).rounded())
            let mpsH = Int((CGFloat(sourceTex.height) * clampedScale).rounded())
            if mpsW >= 16, mpsH >= 16, mpsW < sourceTex.width, mpsH < sourceTex.height, mpsW <= 8192, mpsH <= 8192 {
                let mpsDesc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .rgba16Float,
                    width: mpsW,
                    height: mpsH,
                    mipmapped: false
                )
                mpsDesc.usage = [.shaderRead, .shaderWrite]
                mpsDesc.storageMode = .private
                if let mpsTex = device.makeTexture(descriptor: mpsDesc) {
                    mpsLanczosScaler.encode(
                        commandBuffer: cmdBuf,
                        sourceTexture: sourceTex,
                        destinationTexture: mpsTex
                    )
                    drawTexture = mpsTex
                    drawImageSize = CGSize(width: mpsW, height: mpsH)
                    drawScale = clampedScale * (CGFloat(sourceTex.width) / CGFloat(mpsW))
                    drawFilterMode = 0
                }
            }
        } else if upscaleFilter == .neuralEngine && clampedScale > 1.01, let nTex = neuralTexture {
            drawTexture = sourceTex
            blendNeuralTexture = nTex
            drawImageSize = imageSize
            drawScale = clampedScale
            drawFilterMode = 0
            drawNeuralBlend = min(max(neuralStrength, 0.0), 1.0)
            drawNeuralScale = Float(neuralScaleFactor)
        } else if upscaleFilter == .metalFX && clampedScale > 1.001 && MTLFXSpatialScalerDescriptor.supportsDevice(device) {
            let inW = sourceTex.width
            let inH = sourceTex.height
            let maxScaleByDim = min(8192.0 / CGFloat(inW), 8192.0 / CGFloat(inH))
            let mfxScale = min(clampedScale, 4.0, maxScaleByDim)
            let mfxW = Int((CGFloat(inW) * mfxScale).rounded())
            let mfxH = Int((CGFloat(inH) * mfxScale).rounded())

            if mfxW > inW && mfxH > inH {
                let isHDRSource = (sourceTex.pixelFormat == .rgba16Float)
                let mfxDesc = MTLFXSpatialScalerDescriptor()
                mfxDesc.inputWidth = inW
                mfxDesc.inputHeight = inH
                mfxDesc.outputWidth = mfxW
                mfxDesc.outputHeight = mfxH
                mfxDesc.colorTextureFormat = isHDRSource ? .rgba16Float : .rgba8Unorm
                mfxDesc.outputTextureFormat = isHDRSource ? .rgba16Float : .rgba8Unorm
                mfxDesc.colorProcessingMode = isHDRSource ? .hdr : .perceptual

                let mfxOutDesc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: isHDRSource ? .rgba16Float : .rgba8Unorm,
                    width: mfxW,
                    height: mfxH,
                    mipmapped: false
                )
                mfxOutDesc.usage = isHDRSource
                    ? [.shaderRead, .shaderWrite, .renderTarget]
                    : [.shaderRead, .shaderWrite, .renderTarget, .pixelFormatView]
                mfxOutDesc.storageMode = .private

                if let scaler = mfxDesc.makeSpatialScaler(device: device),
                   let mfxOutTex = device.makeTexture(descriptor: mfxOutDesc) {
                    let inputTex: MTLTexture? = isHDRSource
                        ? sourceTex
                        : sourceTex.makeTextureView(pixelFormat: .rgba8Unorm, textureType: .type2D, levels: 0..<1, slices: 0..<1)
                    let sampleTex: MTLTexture? = isHDRSource
                        ? mfxOutTex
                        : mfxOutTex.makeTextureView(pixelFormat: .rgba8Unorm_srgb)

                    if let inputTex, let sampleTex {
                        scaler.colorTexture = inputTex
                        scaler.outputTexture = mfxOutTex
                        scaler.inputContentWidth = inW
                        scaler.inputContentHeight = inH
                        scaler.encode(commandBuffer: cmdBuf)
                        drawTexture = sampleTex
                        drawImageSize = CGSize(width: mfxW, height: mfxH)
                        drawScale = clampedScale * (CGFloat(inW) / CGFloat(mfxW))
                        drawFilterMode = 0
                    }
                }
            }
        }

        let passDesc = MTLRenderPassDescriptor()
        passDesc.colorAttachments[0].texture = outTex
        passDesc.colorAttachments[0].loadAction = .clear
        passDesc.colorAttachments[0].storeAction = .store
        passDesc.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) else {
            return nil
        }

        let flagsMask: Int32 = (isFlippedHorizontal ? 1 : 0) | (isFlippedVertical ? 2 : 0)
        var uniforms = ShaderUniforms(
            viewportSize: SIMD2<Float>(Float(outW), Float(outH)),
            imageSize: SIMD2<Float>(Float(drawImageSize.width), Float(drawImageSize.height)),
            panOffset: SIMD2<Float>(0, 0),
            scale: Float(drawScale),
            filterMode: drawFilterMode,
            neuralBlend: drawNeuralBlend,
            neuralScaleFactor: drawNeuralScale,
            rotationQuarterTurns: Int32(rotationQuarterTurns),
            flipMask: flagsMask,
            backgroundColor: SIMD4<Float>(0, 0, 0, 0)
        )

        encoder.setRenderPipelineState(sdrPipelineState)
        encoder.setFragmentTexture(drawTexture, index: 0)
        encoder.setFragmentTexture(blendNeuralTexture ?? drawTexture, index: 1)
        encoder.setFragmentTexture(sourceTex, index: 2)
        encoder.setFragmentSamplerState(linearMipSampler, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        cmdBuf.commit()
        cmdBuf.waitUntilCompleted()

        let bytesPerRow = outW * 4
        var pixelData = Data(count: bytesPerRow * outH)
        pixelData.withUnsafeMutableBytes { rawBuf in
            if let base = rawBuf.baseAddress {
                outTex.getBytes(
                    base,
                    bytesPerRow: bytesPerRow,
                    from: MTLRegionMake2D(0, 0, outW, outH),
                    mipmapLevel: 0
                )
            }
        }

        guard let provider = CGDataProvider(data: pixelData as CFData) else { return nil }
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

        return CGImage(
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    // MARK: - On-Demand Metal Rendering

    public func renderNow() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        guard let drawable = metalLayer.nextDrawable() else { return }
        guard let cmdBuf = commandQueue.makeCommandBuffer() else { return }

        var drawTexture: MTLTexture?
        var blendNeuralTexture: MTLTexture?
        var drawImageSize = imageSize
        var drawScale = scale
        var drawFilterMode: Int32 = (upscaleFilter == .metalFX || upscaleFilter == .neuralEngine) ? 0 : Int32(upscaleFilter.rawValue)
        var drawNeuralBlend: Float = 0.0
        var drawNeuralScale: Float = 1.0

        if currentFrameIndex < frameTextures.count {
            let sourceTex = frameTextures[currentFrameIndex]
            if isComparingBaseline {
                // Baseline A/B compare: Hardware Mipmaps for downscale, Lanczos-3 for upscale
                drawTexture = sourceTex
                drawImageSize = imageSize
                drawScale = scale
                drawFilterMode = 0
            } else if scale < 0.999, let mps = resolveMPSDownscaleTexture(for: sourceTex, commandBuffer: cmdBuf) {
                drawTexture = mps.texture
                drawImageSize = CGSize(width: mps.texture.width, height: mps.texture.height)
                drawScale = mps.effectiveScale
                drawFilterMode = 0
            } else if upscaleFilter == .neuralEngine && scale > 1.01 {
                if let nTex = neuralTexture {
                    drawTexture = sourceTex
                    blendNeuralTexture = nTex
                    drawImageSize = imageSize
                    drawScale = scale
                    drawFilterMode = 0
                    drawNeuralBlend = min(max(neuralStrength, 0.0), 1.0)
                    drawNeuralScale = Float(neuralScaleFactor)
                } else {
                    maybeStartNeuralUpscale()
                    drawTexture = sourceTex
                }
            } else if let mfx = resolveMetalFXTexture(for: sourceTex, commandBuffer: cmdBuf) {
                drawTexture = mfx.texture
                drawImageSize = CGSize(width: mfx.texture.width, height: mfx.texture.height)
                drawScale = mfx.effectiveScale
                drawFilterMode = 0 // Lanczos-3 if zoomed further past MetalFX's 4x cap
            } else {
                drawTexture = sourceTex
            }
        }

        let bgRGB = canvasBackground.linearRGB
        let passDesc = MTLRenderPassDescriptor()
        passDesc.colorAttachments[0].texture = drawable.texture
        passDesc.colorAttachments[0].loadAction = .clear
        passDesc.colorAttachments[0].storeAction = .store
        passDesc.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(bgRGB.x),
            green: Double(bgRGB.y),
            blue: Double(bgRGB.z),
            alpha: 1.0
        )

        guard let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: passDesc) else {
            return
        }

        if let tex = drawTexture {
            let sourceTex = frameTextures[currentFrameIndex]
            let flagsMask: Int32 =
                (isFlippedHorizontal ? 1 : 0) |
                (isFlippedVertical ? 2 : 0) |
                (useHDRLayer ? 4 : 0) |
                (canvasBackground == .blurred ? 8 : 0)

            var uniforms = ShaderUniforms(
                viewportSize: SIMD2<Float>(Float(metalLayer.drawableSize.width), Float(metalLayer.drawableSize.height)),
                imageSize: SIMD2<Float>(Float(drawImageSize.width), Float(drawImageSize.height)),
                panOffset: SIMD2<Float>(Float(panOffset.x), Float(panOffset.y)),
                scale: Float(drawScale),
                filterMode: drawFilterMode,
                neuralBlend: drawNeuralBlend,
                neuralScaleFactor: drawNeuralScale,
                rotationQuarterTurns: Int32(rotationQuarterTurns),
                flipMask: flagsMask,
                backgroundColor: SIMD4<Float>(bgRGB.x, bgRGB.y, bgRGB.z, 1.0)
            )

            encoder.setRenderPipelineState(useHDRLayer ? hdrPipelineState : sdrPipelineState)
            encoder.setFragmentTexture(tex, index: 0)
            encoder.setFragmentTexture(blendNeuralTexture ?? tex, index: 1)
            encoder.setFragmentTexture(sourceTex, index: 2)
            encoder.setFragmentSamplerState(linearMipSampler, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<ShaderUniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }

        encoder.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }

    // MARK: - Metal Shaders (Lanczos-3, Catmull-Rom Bicubic, Mipmap Downscale, 1:1 Exact)

    private static let metalShaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float2 viewportSize;
        float2 imageSize;
        float2 panOffset;
        float scale;
        int filterMode; // 0 = Lanczos-3, 1 = Catmull-Rom Bicubic, 2 = Bilinear
        float neuralBlend;
        float neuralScaleFactor;
        int rotationQuarterTurns; // 0, 1 (90 CW), 2 (180), 3 (270 CW)
        int flipMask; // bit 0 = horizontal (mirror), bit 1 = vertical
        float4 backgroundColor;
    };

    struct VertexOut {
        float4 position [[position]];
    };

    vertex VertexOut fullscreenVertex(uint vid [[vertex_id]]) {
        // Full-screen oversized triangle
        float2 pos[3] = {
            float2(-1.0, -1.0),
            float2( 3.0, -1.0),
            float2(-1.0,  3.0)
        };
        VertexOut out;
        out.position = float4(pos[vid], 0.0, 1.0);
        return out;
    }

    inline float lanczos3Weight(float x) {
        float ax = abs(x);
        if (ax < 1e-5) return 1.0;
        if (ax >= 3.0) return 0.0;
        float pix = M_PI_F * ax;
        return (sin(pix) * sin(pix / 3.0)) / (pix * pix / 3.0);
    }

    inline float catmullRomWeight(float x) {
        float ax = abs(x);
        if (ax < 1.0) {
            return (1.5 * ax - 2.5) * ax * ax + 1.0;
        } else if (ax < 2.0) {
            return ((-0.5 * ax + 2.5) * ax - 4.0) * ax + 2.0;
        }
        return 0.0;
    }

    inline float4 sampleClamped(texture2d<float> tex, int2 coord, int2 maxCoord) {
        int2 c = clamp(coord, int2(0), maxCoord);
        return tex.read(uint2(c));
    }

    inline float4 sampleLanczos3(texture2d<float> tex, float2 imgPx, int2 maxCoord, bool preserveHDR) {
        float2 p = imgPx - 0.5;
        int2 base = int2(floor(p));
        float2 f = p - float2(base);

        float wx[6];
        float wy[6];
        for (int i = 0; i < 6; ++i) {
            wx[i] = lanczos3Weight(float(i - 2) - f.x);
            wy[i] = lanczos3Weight(float(i - 2) - f.y);
        }

        float4 accum = float4(0.0);
        float wSum = 0.0;
        for (int j = 0; j < 6; ++j) {
            float4 rowAccum = float4(0.0);
            float rowW = 0.0;
            for (int i = 0; i < 6; ++i) {
                float w = wx[i];
                rowAccum += sampleClamped(tex, base + int2(i - 2, j - 2), maxCoord) * w;
                rowW += w;
            }
            accum += rowAccum * wy[j];
            wSum += rowW * wy[j];
        }
        float4 res = accum / max(wSum, 1e-5);
        if (preserveHDR) {
            return float4(max(res.rgb, float3(0.0)), clamp(res.a, 0.0, 1.0));
        }
        return clamp(res, 0.0, 1.0);
    }

    inline float3 sampleAmbientBackground(
        texture2d<float> bgTex,
        sampler mipSampler,
        float2 fragPos,
        constant Uniforms& u
    ) {
        // Aspect-fill the viewport with the source texture's lowest mip levels for a soft ambient glow
        float2 vp = max(u.viewportSize, float2(1.0));
        float2 texSize = float2(bgTex.get_width(), bgTex.get_height());
        float2 orientedSize = ((u.rotationQuarterTurns & 1) != 0) ? float2(texSize.y, texSize.x) : texSize;
        float fillScale = max(vp.x / max(orientedSize.x, 1.0), vp.y / max(orientedSize.y, 1.0));

        float2 c = fragPos - vp * 0.5;
        if ((u.flipMask & 1) != 0) c.x = -c.x;
        if ((u.flipMask & 2) != 0) c.y = -c.y;

        float2 rc = c;
        if (u.rotationQuarterTurns == 1) {
            rc = float2(c.y, -c.x);
        } else if (u.rotationQuarterTurns == 2) {
            rc = float2(-c.x, -c.y);
        } else if (u.rotationQuarterTurns == 3) {
            rc = float2(-c.y, c.x);
        }

        float2 uv = (rc / fillScale + texSize * 0.5) / texSize;
        float mipCount = float(bgTex.get_num_mip_levels());
        float lod = clamp(mipCount - 4.0, 2.0, max(2.0, mipCount - 1.0));

        // 9-tap wide disc sample across the coarse mip level for a silky-smooth colorful glow
        float2 r = float2(0.045, 0.045);
        float3 col = bgTex.sample(mipSampler, uv, level(lod)).rgb * 0.24;
        col += bgTex.sample(mipSampler, uv + float2( r.x,  0.0), level(lod)).rgb * 0.11;
        col += bgTex.sample(mipSampler, uv + float2(-r.x,  0.0), level(lod)).rgb * 0.11;
        col += bgTex.sample(mipSampler, uv + float2( 0.0,  r.y), level(lod)).rgb * 0.11;
        col += bgTex.sample(mipSampler, uv + float2( 0.0, -r.y), level(lod)).rgb * 0.11;
        col += bgTex.sample(mipSampler, uv + float2( r.x,  r.y), level(lod)).rgb * 0.08;
        col += bgTex.sample(mipSampler, uv + float2(-r.x,  r.y), level(lod)).rgb * 0.08;
        col += bgTex.sample(mipSampler, uv + float2( r.x, -r.y), level(lod)).rgb * 0.08;
        col += bgTex.sample(mipSampler, uv + float2(-r.x, -r.y), level(lod)).rgb * 0.08;

        // Gently boost color saturation so the ambient glow pulls rich tones from the photo
        col = clamp(col, 0.0, 1.0);
        float luma = dot(col, float3(0.22897, 0.69174, 0.07929));
        col = max(mix(float3(luma), col, 1.4), float3(0.0));

        // Soft brightness + gentle edge vignette so the foreground photo remains the clear hero
        float2 normPos = (fragPos / vp) * 2.0 - 1.0;
        float vig = clamp(1.0 - dot(normPos, normPos) * 0.18, 0.62, 1.0);
        return clamp(col * 0.30 * vig, 0.0, 1.0);
    }

    fragment float4 imageFragment(
        VertexOut in [[stage_in]],
        texture2d<float> imgTex [[texture(0)]],
        texture2d<float> neuralTex [[texture(1)]],
        texture2d<float> bgTex [[texture(2)]],
        sampler mipSampler [[sampler(0)]],
        constant Uniforms& u [[buffer(0)]]
    ) {
        bool useBlurredBG = ((u.flipMask & 8) != 0);

        float2 centered = in.position.xy - u.viewportSize * 0.5 - u.panOffset;
        if ((u.flipMask & 1) != 0) {
            centered.x = -centered.x;
        }
        if ((u.flipMask & 2) != 0) {
            centered.y = -centered.y;
        }
        float2 rotCentered = centered;
        if (u.rotationQuarterTurns == 1) {
            rotCentered = float2(centered.y, -centered.x);
        } else if (u.rotationQuarterTurns == 2) {
            rotCentered = float2(-centered.x, -centered.y);
        } else if (u.rotationQuarterTurns == 3) {
            rotCentered = float2(-centered.y, centered.x);
        }
        float2 imgPx = rotCentered / u.scale + u.imageSize * 0.5;

        if (imgPx.x < 0.0 || imgPx.y < 0.0 || imgPx.x >= u.imageSize.x || imgPx.y >= u.imageSize.y) {
            if (useBlurredBG) {
                return float4(sampleAmbientBackground(bgTex, mipSampler, in.position.xy, u), 1.0);
            }
            return u.backgroundColor;
        }

        int2 maxCoord = int2(u.imageSize) - int2(1);
        bool preserveHDR = ((u.flipMask & 4) != 0);
        float4 sampled = float4(0.0);

        if (u.neuralBlend < 0.999) {
            if (abs(u.scale - 1.0) < 0.001) {
                // Exact 1:1 physical pixel mapping
                sampled = sampleClamped(imgTex, int2(floor(imgPx)), maxCoord);
            } else if (u.scale < 1.0) {
                // Hardware mipmapped trilinear downscale with slight crispness bias
                float2 uv = imgPx / u.imageSize;
                float lod = max(0.0, log2(1.0 / u.scale) - 0.25);
                sampled = imgTex.sample(mipSampler, uv, level(lod));
            } else if (u.filterMode == 0) {
                // Lanczos-3 6x6 separable upscale in linear light
                sampled = sampleLanczos3(imgTex, imgPx, maxCoord, preserveHDR);
            } else if (u.filterMode == 1) {
                // Catmull-Rom Bicubic 4x4 separable upscale in linear light
                float2 p = imgPx - 0.5;
                int2 base = int2(floor(p));
                float2 f = p - float2(base);

                float wx[4];
                float wy[4];
                for (int i = 0; i < 4; ++i) {
                    wx[i] = catmullRomWeight(float(i - 1) - f.x);
                    wy[i] = catmullRomWeight(float(i - 1) - f.y);
                }

                float4 accum = float4(0.0);
                float wSum = 0.0;
                for (int j = 0; j < 4; ++j) {
                    float4 rowAccum = float4(0.0);
                    float rowW = 0.0;
                    for (int i = 0; i < 4; ++i) {
                        float w = wx[i];
                        rowAccum += sampleClamped(imgTex, base + int2(i - 1, j - 1), maxCoord) * w;
                        rowW += w;
                    }
                    accum += rowAccum * wy[j];
                    wSum += rowW * wy[j];
                }
                float4 res = accum / max(wSum, 1e-5);
                sampled = preserveHDR ? float4(max(res.rgb, float3(0.0)), clamp(res.a, 0.0, 1.0)) : clamp(res, 0.0, 1.0);
            } else {
                // Hardware bilinear upscale
                float2 uv = imgPx / u.imageSize;
                sampled = imgTex.sample(mipSampler, uv, level(0.0));
            }
        }

        if (u.neuralBlend > 0.001) {
            float neuralEffScale = u.scale / max(u.neuralScaleFactor, 1.0);
            float2 uv = imgPx / u.imageSize;
            int2 neuralMaxCoord = int2(neuralTex.get_width(), neuralTex.get_height()) - int2(1);
            float4 neuralSample;

            if (abs(neuralEffScale - 1.0) < 0.001) {
                neuralSample = sampleClamped(neuralTex, int2(floor(imgPx * u.neuralScaleFactor)), neuralMaxCoord);
            } else if (neuralEffScale < 1.0) {
                float lod = max(0.0, log2(1.0 / neuralEffScale) - 0.25);
                neuralSample = neuralTex.sample(mipSampler, uv, level(lod));
            } else {
                neuralSample = sampleLanczos3(neuralTex, imgPx * u.neuralScaleFactor, neuralMaxCoord, false);
            }

            if (u.neuralBlend >= 0.999) {
                sampled = neuralSample;
            } else {
                sampled = mix(sampled, neuralSample, u.neuralBlend);
            }
        }

        // Clamp negative ringing overshoot (preserving HDR values > 1.0 when EDR is active)
        if (preserveHDR) {
            sampled.rgb = max(sampled.rgb, float3(0.0));
            sampled.a = clamp(sampled.a, 0.0, 1.0);
        } else {
            sampled = clamp(sampled, 0.0, 1.0);
        }
        float3 backdrop = useBlurredBG
            ? sampleAmbientBackground(bgTex, mipSampler, in.position.xy, u)
            : u.backgroundColor.rgb;
        float3 rgb = sampled.rgb + backdrop * (1.0 - sampled.a);
        return float4(rgb, 1.0);
    }
    """
}
