import Foundation
import CoreVideo
import simd

/// How to turn a decoded phone frame's Y'CbCr values into linear sRGB, from the colour tags on the frame.
/// The numbers reproduce what Core Image does with the same tags, so both paths give the same picture.
struct VideoColor: Equatable {
    /// Matrix, primaries and transfer function as CoreVideo names them; nil where the stream says nothing.
    struct Tags: Equatable {
        let matrix: String?, primaries: String?, transfer: String?
        init(_ pixel: CVPixelBuffer) {
            func tag(_ key: CFString) -> String? { CVBufferCopyAttachment(pixel, key, nil) as? String }
            matrix = tag(kCVImageBufferYCbCrMatrixKey)
            primaries = tag(kCVImageBufferColorPrimariesKey)
            transfer = tag(kCVImageBufferTransferFunctionKey)
        }
    }
    let toRGB: simd_float3x3
    let toSRGB: simd_float3x3
    /// Core Image decodes BT.709 and BT.2020 video with gamma 1.961, and other video with the sRGB curve.
    let videoGamma: Bool

    /// Red and blue luma shares.
    private static let matrices: [String: (red: Double, blue: Double)] = [
        kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String: (0.2126, 0.0722),
        kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String: (0.299, 0.114),
        kCVImageBufferYCbCrMatrix_ITU_R_2020 as String: (0.2627, 0.0593)
    ]
    /// Red, green and blue chromaticities.
    private static let sRGB = [SIMD2(0.64, 0.33), SIMD2(0.30, 0.60), SIMD2(0.15, 0.06)]
    private static let primaries: [String: [SIMD2<Double>]] = [
        kCVImageBufferColorPrimaries_ITU_R_709_2 as String: sRGB,
        kCVImageBufferColorPrimaries_SMPTE_C as String: [SIMD2(0.63, 0.34), SIMD2(0.31, 0.595), SIMD2(0.155, 0.07)],
        kCVImageBufferColorPrimaries_EBU_3213 as String: [SIMD2(0.64, 0.33), SIMD2(0.29, 0.60), SIMD2(0.15, 0.06)],
        kCVImageBufferColorPrimaries_P3_D65 as String: [SIMD2(0.68, 0.32), SIMD2(0.265, 0.69), SIMD2(0.15, 0.06)],
        kCVImageBufferColorPrimaries_ITU_R_2020 as String: [SIMD2(0.708, 0.292), SIMD2(0.17, 0.797), SIMD2(0.131, 0.046)]
    ]
    private static let videoGammas: [String: Bool] = [
        kCVImageBufferTransferFunction_ITU_R_709_2 as String: true,
        kCVImageBufferTransferFunction_ITU_R_2020 as String: true,
        kCVImageBufferTransferFunction_sRGB as String: false
    ]

    /// Nil for tags this path does not reproduce, such as HDR; those frames stay with Core Image.
    init?(_ tags: Tags) {
        guard let (red, blue) = tags.matrix.map({ Self.matrices[$0] }) ?? (0.2126, 0.0722),
              let taggedPrimaries = tags.primaries.map({ Self.primaries[$0] }) ?? Self.sRGB,
              let taggedGamma = tags.transfer.map({ Self.videoGammas[$0] }) ?? false else { return nil }
        // Core Image needs both to know the colour space; with only one it treats the frame as sRGB.
        let complete = tags.primaries != nil && tags.transfer != nil
        let primaries = complete ? taggedPrimaries : Self.sRGB
        videoGamma = complete && taggedGamma
        // Columns are Y', Cb and Cr after removing the video-range offsets.
        let green = 1 - red - blue
        let luma = 255.0 / 219, chroma = 255.0 / 224
        toRGB = Self.single(simd_double3x3(
            SIMD3(repeating: luma),
            SIMD3(0, -2 * (1 - blue) * blue / green, 2 * (1 - blue)) * chroma,
            SIMD3(2 * (1 - red), -2 * (1 - red) * red / green, 0) * chroma))
        toSRGB = primaries == Self.sRGB ? matrix_identity_float3x3 : Self.single(Self.toXYZ(Self.sRGB).inverse * Self.toXYZ(primaries))
    }

    /// RGB to XYZ for primaries with a D65 white point.
    private static func toXYZ(_ primaries: [SIMD2<Double>]) -> simd_double3x3 {
        func xyz(_ c: SIMD2<Double>) -> SIMD3<Double> { SIMD3(c.x / c.y, 1, (1 - c.x - c.y) / c.y) }
        let columns = simd_double3x3(xyz(primaries[0]), xyz(primaries[1]), xyz(primaries[2]))
        let scale = columns.inverse * xyz(SIMD2(0.3127, 0.3290))
        return simd_double3x3(columns.columns.0 * scale.x, columns.columns.1 * scale.y, columns.columns.2 * scale.z)
    }
    private static func single(_ m: simd_double3x3) -> simd_float3x3 {
        simd_float3x3(simd_float(m.columns.0), simd_float(m.columns.1), simd_float(m.columns.2))
    }
}
