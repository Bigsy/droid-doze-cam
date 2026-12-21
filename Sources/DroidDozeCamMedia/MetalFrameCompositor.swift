import Foundation
import CoreVideo
import Metal
import MetalPerformanceShaders
import simd
import DroidDozeCamCore

/// Converts, turns, scales and blurs a frame in one GPU submission. Core Image needs one submission to
/// convert the phone's frame and another for each effect, and gets and recycles IOSurface intermediates
/// for them; that costs far more CPU than the GPU work itself.
/// Use only from the owning FrameRenderer's queue.
final class MetalFrameCompositor {
    /// Where each output pixel comes from in the source.
    struct Geometry {
        /// Source texture coordinates per output pixel, from the centre of both pictures.
        let turn: simd_float2x2
        /// Half the picture's size in output pixels. Outside it the output is black.
        let half: SIMD2<Float>
        /// Source pixels per output pixel.
        let step: Double

        static func identity(_ size: VideoSize) -> Geometry {
            Geometry(sourceWidth: size.width, sourceHeight: size.height, size: size, rotation: 0, mirror: false, fit: .fit, zoom: 1)
        }
        init(sourceWidth: Int, sourceHeight: Int, size: VideoSize, rotation: Int, mirror: Bool, fit: FitMode, zoom: Double) {
            let source = SIMD2(Double(sourceWidth), Double(sourceHeight))
            let upright = (rotation % 180 == 0 ? source : SIMD2(source.y, source.x)) / zoom
            let ratio = SIMD2(Double(size.width), Double(size.height)) / upright
            let scale = fit == .fill ? max(ratio.x, ratio.y) : min(ratio.x, ratio.y)
            // Undo the mirror, then the clockwise rotation, for a step right and a step down in the output.
            func sourceStep(_ x: Double, _ y: Double) -> SIMD2<Float> {
                let x = mirror ? -x : x
                let turned: SIMD2<Double>
                switch rotation {
                case 90: turned = SIMD2(y, -x)
                case 180: turned = SIMD2(-x, -y)
                case 270: turned = SIMD2(-y, x)
                default: turned = SIMD2(x, y)
                }
                return simd_float(turned / scale / source)
            }
            turn = simd_float2x2(sourceStep(1, 0), sourceStep(0, 1))
            half = simd_float(upright * scale / 2)
            step = 1 / scale
        }
    }
    struct Blur {
        /// Person mask, OneComponent8 at any size. A missing mask blurs the whole frame.
        let mask: CVPixelBuffer?
        /// Gaussian sigma in output pixels.
        let radius: Double
    }

    /// Matches `Source` in the shader.
    private struct Source {
        var toRGB = matrix_identity_float3x3
        var toSRGB = matrix_identity_float3x3
        var turn: simd_float2x2
        var half: SIMD2<Float>
        var outputSize: SIMD2<Float>
        var planar: UInt32 = 0
        var videoGamma: UInt32 = 0
        /// Samples along each side of one pixel of the pass, so that shrinking does not skip source pixels.
        var taps: UInt32 = 1
    }
    /// BGRA frames are read through an sRGB view, so every blend happens in linear light like Core Image.
    private static let shader = """
    #include <metal_stdlib>
    using namespace metal;
    struct Source {
        float3x3 toRGB, toSRGB;
        float2x2 turn;
        float2 half_, outputSize;
        uint planar, videoGamma, taps;
    };
    constexpr sampler linear(filter::linear, address::clamp_to_edge);

    static float3 decode(float3 c, uint videoGamma) {
        float3 v = abs(c);
        float3 l = videoGamma ? max(powr(v, 1.961), v / 16.0)
                              : select(powr((v + 0.055) / 1.055, 2.4), v / 12.92, v <= 0.04045);
        return sign(c) * l;
    }
    static float3 encode(float3 c) {
        c = saturate(c);
        return select(1.055 * powr(c, 1.0 / 2.4) - 0.055, 12.92 * c, c <= 0.0031308);
    }
    /// Linear colour of the output area centred `d` output pixels from the middle and `area` pixels wide.
    static float3 picture(texture2d<float, access::sample> first, texture2d<float, access::sample> chroma,
                          constant Source &s, float2 d, float area) {
        float3 sum = 0;
        for (uint i = 0; i < s.taps; i++) for (uint j = 0; j < s.taps; j++) {
            float2 at = d + ((float2(i, j) + 0.5) / float(s.taps) - 0.5) * area;
            float2 uv = s.turn * at + 0.5;
            float3 c = first.sample(linear, uv).rgb;
            if (s.planar) {
                float3 ycc = float3(c.r - 16.0 / 255.0, chroma.sample(linear, uv).rg - 128.0 / 255.0);
                c = saturate(s.toSRGB * decode(s.toRGB * ycc, s.videoGamma));
            }
            float2 inside = saturate(s.half_ - abs(at) + 0.5);
            sum += c * inside.x * inside.y;
        }
        return sum / float(s.taps * s.taps);
    }
    kernel void convertFrame(texture2d<float, access::sample> first [[texture(0)]],
                             texture2d<float, access::sample> chroma [[texture(1)]],
                             texture2d<float, access::write> output [[texture(2)]],
                             constant Source &s [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        output.write(float4(encode(picture(first, chroma, s, float2(gid) + 0.5 - s.outputSize / 2, 1)), 1), gid);
    }
    kernel void shrinkFrame(texture2d<float, access::sample> first [[texture(0)]],
                            texture2d<float, access::sample> chroma [[texture(1)]],
                            texture2d<float, access::write> output [[texture(2)]],
                            constant Source &s [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float2 scale = s.outputSize / float2(output.get_width(), output.get_height());
        output.write(float4(picture(first, chroma, s, (float2(gid) + 0.5) * scale - s.outputSize / 2, scale.x), 1), gid);
    }
    kernel void blendFrame(texture2d<float, access::sample> first [[texture(0)]],
                           texture2d<float, access::sample> chroma [[texture(1)]],
                           texture2d<float, access::write> output [[texture(2)]],
                           texture2d<float, access::sample> background [[texture(3)]],
                           texture2d<float, access::sample> mask [[texture(4)]],
                           constant Source &s [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
        float2 at = float2(gid) + 0.5, uv = at / s.outputSize;
        float3 sharp = picture(first, chroma, s, at - s.outputSize / 2, 1);
        output.write(float4(encode(mix(background.sample(linear, uv).rgb, sharp, mask.sample(linear, uv).r)), 1), gid);
    }
    """
    /// Blur a quarter-size copy: the lightest strength (radius 8) is still sigma 2 there.
    private static let downscale = 4
    private let device: MTLDevice
    private let size: VideoSize
    private let queue: MTLCommandQueue
    private let convert, shrink, blend: MTLComputePipelineState
    private let cache: CVMetalTextureCache
    private let empty: MTLTexture
    private var background: (small: MTLTexture, blurred: MTLTexture)?
    private var blurKernel: (radius: Double, kernel: MPSImageGaussianBlur)?
    private var uploadedMask: (source: CVPixelBuffer, texture: MTLTexture)?
    private var color: (tags: VideoColor.Tags, value: VideoColor?)?

    init(device: MTLDevice, size: VideoSize) throws {
        guard MPSSupportsMTLDevice(device), let queue = device.makeCommandQueue() else {
            throw DroidDozeCamError.message("Metal Performance Shaders are unavailable.")
        }
        self.device = device; self.size = size; self.queue = queue
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw DroidDozeCamError.message("Missing \(name) shader.") }
            return try device.makeComputePipelineState(function: function)
        }
        convert = try pipeline("convertFrame"); shrink = try pipeline("shrinkFrame"); blend = try pipeline("blendFrame")
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess, let cache else {
            throw DroidDozeCamError.message("Cannot create a Metal texture cache.")
        }
        self.cache = cache
        empty = try Self.texture(device, .r8Unorm, 1, 1, gpuOnly: false)
        var zero: UInt8 = 0
        empty.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 1)
    }

    private static func texture(_ device: MTLDevice, _ format: MTLPixelFormat, _ width: Int, _ height: Int, gpuOnly: Bool) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        if gpuOnly { descriptor.storageMode = .private }
        guard let texture = device.makeTexture(descriptor: descriptor) else { throw DroidDozeCamError.message("Cannot allocate a Metal texture.") }
        return texture
    }

    /// True for decoded phone frames whose colours this reproduces, and for finished BGRA frames.
    func accepts(_ input: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetIOSurface(input) != nil else { return false }
        switch CVPixelBufferGetPixelFormatType(input) {
        case VideoFrames.pixelFormat: return true
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: return videoColor(input) != nil
        default: return false
        }
    }
    private func videoColor(_ input: CVPixelBuffer) -> VideoColor? {
        let tags = VideoColor.Tags(input)
        if let color, color.tags == tags { return color.value }
        let value = VideoColor(tags)
        color = (tags, value)
        return value
    }

    /// Writes `input` into `output`, an IOSurface-backed 32BGRA frame of the output size, blurred when `blur`
    /// is set. `sharp` also gets the picture without blur. Returns after the GPU has finished writing.
    func render(_ input: CVPixelBuffer, geometry: Geometry, blur: Blur?, into output: CVPixelBuffer, sharp: CVPixelBuffer? = nil) throws {
        var wrapped: [CVMetalTexture] = [] // Keeps the IOSurface textures alive until the GPU completes.
        func wrap(_ pixel: CVPixelBuffer, _ format: MTLPixelFormat, plane: Int = 0) throws -> MTLTexture {
            let planar = CVPixelBufferIsPlanar(pixel)
            let width = planar ? CVPixelBufferGetWidthOfPlane(pixel, plane) : CVPixelBufferGetWidth(pixel)
            let height = planar ? CVPixelBufferGetHeightOfPlane(pixel, plane) : CVPixelBufferGetHeight(pixel)
            var reference: CVMetalTexture?
            guard CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, cache, pixel, nil, format,
                    width, height, plane, &reference) == kCVReturnSuccess,
                  let reference, let texture = CVMetalTextureGetTexture(reference) else {
                throw DroidDozeCamError.message("Cannot expose a frame as a Metal texture.")
            }
            wrapped.append(reference); return texture
        }
        var source = Source(turn: geometry.turn, half: geometry.half, outputSize: SIMD2(Float(size.width), Float(size.height)))
        let first, chroma: MTLTexture
        if CVPixelBufferGetPixelFormatType(input) == VideoFrames.pixelFormat {
            first = try wrap(input, .bgra8Unorm_srgb); chroma = empty
        } else {
            guard let color = videoColor(input) else { throw DroidDozeCamError.message("Unsupported video colours.") }
            source.toRGB = color.toRGB; source.toSRGB = color.toSRGB
            source.planar = 1; source.videoGamma = color.videoGamma ? 1 : 0
            first = try wrap(input, .r8Unorm); chroma = try wrap(input, .rg8Unorm, plane: 1)
        }
        guard let commands = queue.makeCommandBuffer() else { throw DroidDozeCamError.message("Cannot create a Metal command buffer.") }
        func encode(_ pipeline: MTLComputePipelineState, to target: MTLTexture, _ extra: [MTLTexture] = [], area: Double = 1) throws {
            guard let encoder = commands.makeComputeCommandEncoder() else { throw DroidDozeCamError.message("Cannot create a Metal compute encoder.") }
            // One bilinear sample covers two source pixels.
            source.taps = UInt32(max(1, (geometry.step * area / 2).rounded(.up)))
            encoder.setComputePipelineState(pipeline)
            encoder.setBytes(&source, length: MemoryLayout<Source>.stride, index: 0)
            for (index, texture) in ([first, chroma, target] + extra).enumerated() { encoder.setTexture(texture, index: index) }
            let threadWidth = pipeline.threadExecutionWidth
            encoder.dispatchThreads(MTLSize(width: target.width, height: target.height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: threadWidth, height: pipeline.maxTotalThreadsPerThreadgroup / threadWidth, depth: 1))
            encoder.endEncoding()
        }
        if let blur {
            let (small, blurred) = try backgroundTextures()
            if blurKernel?.radius != blur.radius {
                let kernel = MPSImageGaussianBlur(device: device, sigma: Float(blur.radius) / Float(Self.downscale))
                kernel.edgeMode = .clamp
                blurKernel = (blur.radius, kernel)
            }
            try encode(shrink, to: small, area: Double(Self.downscale))
            blurKernel?.kernel.encode(commandBuffer: commands, sourceTexture: small, destinationTexture: blurred)
            try encode(blend, to: wrap(output, .bgra8Unorm), [blurred, blur.mask.map(upload) ?? empty])
        } else {
            try encode(convert, to: wrap(output, .bgra8Unorm))
        }
        if let sharp { try encode(convert, to: wrap(sharp, .bgra8Unorm)) }
        commands.commit()
        commands.waitUntilCompleted()
        withExtendedLifetime(wrapped) {}
        if commands.status == .error {
            throw DroidDozeCamError.message("Frame GPU pass failed: \(commands.error?.localizedDescription ?? "unknown error").")
        }
    }

    private func backgroundTextures() throws -> (small: MTLTexture, blurred: MTLTexture) {
        if let background { return background }
        let width = max(1, size.width / Self.downscale), height = max(1, size.height / Self.downscale)
        let made = (small: try Self.texture(device, .rgba16Float, width, height, gpuOnly: true),
                    blurred: try Self.texture(device, .rgba16Float, width, height, gpuOnly: true))
        background = made
        return made
    }

    /// Copies a mask into a texture once per new mask, whatever memory backs it.
    private func upload(_ mask: CVPixelBuffer) throws -> MTLTexture {
        if let uploadedMask, uploadedMask.source === mask { return uploadedMask.texture }
        let width = CVPixelBufferGetWidth(mask), height = CVPixelBufferGetHeight(mask)
        let texture = try uploadedMask.map(\.texture).flatMap { $0.width == width && $0.height == height ? $0 : nil }
            ?? Self.texture(device, .r8Unorm, width, height, gpuOnly: false)
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(mask) else { throw DroidDozeCamError.message("Cannot read the person mask.") }
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                        withBytes: bytes, bytesPerRow: CVPixelBufferGetBytesPerRow(mask))
        uploadedMask = (mask, texture)
        return texture
    }
}
