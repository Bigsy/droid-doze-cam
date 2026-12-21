import XCTest
import CoreVideo
import Metal
@testable import DroidDozeCamMedia
import DroidDozeCamCore

/// The one-pass Metal path must give the picture that Core Image gives, which these tests use as the reference.
final class FrameProcessingTests: XCTestCase {
    private typealias Tags = (matrix: CFString?, primaries: CFString?, transfer: CFString?)
    private let bt709: Tags = (kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferTransferFunction_ITU_R_709_2)

    override func setUpWithError() throws { try XCTSkipIf(MTLCreateSystemDefaultDevice() == nil, "No Metal device.") }

    /// A decoded phone frame. `value` gives Y', Cb and Cr at a position from 0 to 1.
    private func phoneFrame(_ width: Int, _ height: Int, _ tags: Tags, _ value: (Double, Double) -> (Double, Double, Double)) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any], kCVPixelBufferMetalCompatibilityKey: true] as CFDictionary, &made)
        let frame = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(frame, [])
        for plane in 0...1 {
            let bytes = CVPixelBufferGetBaseAddressOfPlane(frame, plane)!.assumingMemoryBound(to: UInt8.self)
            let w = CVPixelBufferGetWidthOfPlane(frame, plane), h = CVPixelBufferGetHeightOfPlane(frame, plane)
            for y in 0..<h {
                for x in 0..<w {
                    let v = value((Double(x) + 0.5) / Double(w), (Double(y) + 0.5) / Double(h))
                    let at = y * CVPixelBufferGetBytesPerRowOfPlane(frame, plane) + x * (plane + 1)
                    if plane == 0 { bytes[at] = UInt8(v.0.rounded()) }
                    else { bytes[at] = UInt8(v.1.rounded()); bytes[at + 1] = UInt8(v.2.rounded()) }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(frame, [])
        for (key, tag) in [(kCVImageBufferYCbCrMatrixKey, tags.matrix), (kCVImageBufferColorPrimariesKey, tags.primaries),
                           (kCVImageBufferTransferFunctionKey, tags.transfer)] {
            if let tag { CVBufferSetAttachment(frame, key, tag, .shouldPropagate) }
        }
        return frame
    }
    /// Different in every corner, so a wrong turn or flip shows. Stripes also show a shift of part of a pixel.
    private func scene(_ width: Int = 1280, _ height: Int = 720, _ tags: Tags? = nil, stripes: Bool = false) throws -> CVPixelBuffer {
        try phoneFrame(width, height, tags ?? bt709) { x, y in
            (50 + 80 * x + 50 * y + (stripes ? 20 * sin(Double(width) * x * 0.7 + Double(height) * y * 0.4) : 0), 128 + 40 * sin(3 * x), 128 + 40 * cos(4 * y))
        }
    }
    /// Compares every fifth pixel. `far` is the share of them that differ by more than 4 of 255. Pixels about
    /// one source pixel from the edge of `picture` are left out, because Core Image blends a crop's cut edge with black.
    private func difference(_ a: CVPixelBuffer, _ b: CVPixelBuffer, picture: MetalFrameCompositor.Geometry? = nil) -> (mean: Double, far: Double) {
        for p in [a, b] { CVPixelBufferLockBaseAddress(p, .readOnly) }
        defer { for p in [a, b] { CVPixelBufferUnlockBaseAddress(p, .readOnly) } }
        let first = CVPixelBufferGetBaseAddress(a)!.assumingMemoryBound(to: UInt8.self), second = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self)
        let firstRow = CVPixelBufferGetBytesPerRow(a), secondRow = CVPixelBufferGetBytesPerRow(b)
        var sum = 0, far = 0, count = 0
        for y in stride(from: 0, to: CVPixelBufferGetHeight(a), by: 5) {
            for x in stride(from: 0, to: CVPixelBufferGetWidth(a), by: 5) {
                if let picture {
                    let edge = picture.half, margin = 2 + Float(1 / picture.step)
                    let at = SIMD2(Float(x), Float(y)) + 0.5 - SIMD2(Float(CVPixelBufferGetWidth(a)), Float(CVPixelBufferGetHeight(a))) / 2
                    if abs(abs(at.x) - edge.x) < margin || abs(abs(at.y) - edge.y) < margin { continue }
                }
                var worst = 0
                for channel in 0..<3 {
                    let d = abs(Int(first[y * firstRow + x * 4 + channel]) - Int(second[y * secondRow + x * 4 + channel]))
                    sum += d; worst = max(worst, d)
                }
                if worst > 4 { far += 1 }
                count += 1
            }
        }
        return (Double(sum) / Double(count * 3), Double(far) / Double(count))
    }
    private func mask(_ value: (Int) -> UInt8) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, 64, 36, kCVPixelFormatType_OneComponent8, nil, &made)
        let mask = try XCTUnwrap(made)
        CVPixelBufferLockBaseAddress(mask, [])
        let bytes = CVPixelBufferGetBaseAddress(mask)!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<36 { for x in 0..<64 { bytes[y * CVPixelBufferGetBytesPerRow(mask) + x] = value(x) } }
        CVPixelBufferUnlockBaseAddress(mask, [])
        return mask
    }

    func testColoursMatchCoreImageForEveryTagThePhoneMaySend() throws {
        let matrices = [nil, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVImageBufferYCbCrMatrix_ITU_R_601_4, kCVImageBufferYCbCrMatrix_ITU_R_2020]
        let primaries = [nil, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferColorPrimaries_SMPTE_C, kCVImageBufferColorPrimaries_EBU_3213,
                         kCVImageBufferColorPrimaries_P3_D65, kCVImageBufferColorPrimaries_ITU_R_2020]
        let transfers = [nil, kCVImageBufferTransferFunction_ITU_R_709_2, kCVImageBufferTransferFunction_sRGB, kCVImageBufferTransferFunction_ITU_R_2020]
        let renderer = try FrameRenderer(size: .vga)
        for matrix in matrices { for primary in primaries { for transfer in transfers {
            // Flat patches from black to white and across hues, so only the colour conversion is compared.
            let frame = try phoneFrame(640, 480, (matrix, primary, transfer)) { x, y in
                let column = (x * 8).rounded(.down), row = (y * 6).rounded(.down)
                return (16 + 219 * column / 7, 128 + (row == 0 ? 0 : 45 * cos(row)), 128 + (row == 0 ? 0 : 45 * sin(row)))
            }
            let name = "\(matrix as String? ?? "-")/\(primary as String? ?? "-")/\(transfer as String? ?? "-")"
            XCTAssertTrue(renderer.processingDescription(for: frame).hasPrefix("one Metal pass"), name)
            XCTAssertLessThan(difference(try renderer.process(frame, transform: CameraTransform(rotation: 0, mirror: false)).output,
                                         try renderer.convert(frame)).mean, 1, name)
        } } }
    }

    private func compareWithCoreImage(_ frame: CVPixelBuffer, _ size: VideoSize, fits: [FitMode], zooms: [Double]) throws {
        let renderer = try FrameRenderer(size: size)
        for rotation in [0, 90, 180, 270] { for mirror in [false, true] { for fit in fits { for zoom in zooms {
            let picture = MetalFrameCompositor.Geometry(sourceWidth: 1280, sourceHeight: 720, size: size, rotation: rotation,
                                                        mirror: mirror, fit: fit, zoom: zoom)
            let result = difference(
                try renderer.process(frame, transform: CameraTransform(rotation: rotation, mirror: mirror, fit: fit, zoom: zoom)).output,
                try renderer.convert(frame, rotation: rotation, mirror: mirror, fit: fit, zoom: zoom), picture: picture)
            let name = "\(size) rotation \(rotation) mirror \(mirror) \(fit) zoom \(zoom)"
            XCTAssertLessThan(result.mean, 0.5, name)
            XCTAssertLessThan(result.far, 0.001, name)
        } } } }
    }
    func testEveryTurnFlipFitAndZoomMatchesCoreImage() throws {
        let frame = try scene(stripes: true), square = VideoSize(width: 720, height: 720)
        try compareWithCoreImage(frame, .hd, fits: [.fit], zooms: [1, 2])
        // At zoom 1 a turned picture shrinks more than twice, where this path averages pixels that Core Image skips.
        try compareWithCoreImage(frame, .vga, fits: [.fit], zooms: [2])
        try compareWithCoreImage(frame, square, fits: [.fit, .fill], zooms: [1, 2])
    }
    /// Core Image rounds a picture that is not a whole number of pixels before centring it, so it can sit up to
    /// about half a source pixel away. Without stripes that hides, and only a larger mistake shows.
    func testCropsBetweenPixelsStayWithinAPixelOfCoreImage() throws {
        for size in [VideoSize.hd, .vga] { try compareWithCoreImage(try scene(), size, fits: [.fit, .fill], zooms: [1, 1.7, 3.3]) }
    }

    func testBlurMatchesConvertingFirstAndKeepsASharpCopy() throws {
        let renderer = try FrameRenderer(size: .hd)
        let frame = try scene(1920, 1080), transform = CameraTransform(rotation: 0, mirror: true)
        let person = try mask { $0 < 32 ? 255 : 0 }
        let plain = try renderer.convert(frame, mirror: true)
        for candidate in [person, nil] {
            let (output, sharp) = try renderer.process(frame, transform: transform, blur: BackgroundBlur(mask: candidate, radius: 24), keepSharp: true)
            let blurred = difference(output, try renderer.blurBackground(plain, mask: candidate, radius: 24))
            XCTAssertLessThan(blurred.mean, 1)
            XCTAssertLessThan(difference(try XCTUnwrap(sharp), plain).mean, 1)
        }
        XCTAssertNil(try renderer.process(frame, transform: transform, blur: BackgroundBlur(mask: person, radius: 24)).sharp)
    }

    func testHDRAndFinishedFramesStayWithCoreImage() throws {
        let renderer = try FrameRenderer(size: .hd)
        let hdr = try scene(1280, 720, (kCVImageBufferYCbCrMatrix_ITU_R_2020, kCVImageBufferColorPrimaries_ITU_R_2020, kCVImageBufferTransferFunction_ITU_R_2100_HLG))
        XCTAssertTrue(renderer.processingDescription(for: hdr).hasPrefix("Core Image"))
        let transform = CameraTransform(rotation: 0, mirror: false)
        XCTAssertEqual(difference(try renderer.process(hdr, transform: transform).output, try renderer.convert(hdr)).mean, 0)
        let finished = try renderer.testPattern(frame: 3)
        XCTAssertTrue(try renderer.process(finished, transform: transform).output === finished)
        XCTAssertThrowsError(try renderer.process(try scene(), transform: CameraTransform(rotation: 0, mirror: false, zoom: 5)))
    }

    func testThePersonIsFoundTenTimesASecondAtAnyCameraRate() {
        for (rate, expected) in [(15.0, 7.5), (24, 8), (25, 25.0 / 3), (30, 10), (60, 10), (120, 10.9)] {
            var schedule = SegmentationSchedule(), count = 0
            for index in 0..<Int(rate * 60) {
                // Arrival varies by up to 3 ms either way.
                let now = 1000 + Double(index) / rate + 0.003 * sin(Double(index) * 2.3)
                if schedule.isDue(now: now) { schedule.submitted(now: now); count += 1 }
            }
            XCTAssertEqual(Double(count) / 60, expected, accuracy: 0.3, "\(rate) fps")
        }
    }
}
