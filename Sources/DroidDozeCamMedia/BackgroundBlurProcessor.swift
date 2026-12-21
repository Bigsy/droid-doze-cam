import Foundation
import CoreVideo
import CoreML
import Vision
import DroidDozeCamCore

/// Finding the person costs more CPU than everything else done to a frame, so it runs ten times a second.
/// The time is checked only when a frame arrives, so waiting for the full interval would round it up to
/// the next frame and vary the rate with the camera's; the allowance keeps 30 and 60 fps at ten.
struct SegmentationSchedule {
    static let interval = 0.1
    static let allowance = 0.01
    private var last = -Double.infinity
    func isDue(now: Double) -> Bool { now - last >= Self.interval - Self.allowance }
    mutating func submitted(now: Double) { last = now }
}

/// Segmentation runs independently of the camera's frame clock. Rendering uses the newest
/// completed mask, so a slow inference cannot stall the virtual camera or build a frame queue.
public final class BackgroundBlurProcessor {
    private let request = VNGeneratePersonSegmentationRequest()
    private let worker = DispatchQueue(label: "DroidDozeCam.personSegmentation", qos: .userInitiated)
    private let lock = NSLock()
    private var mask: CVPixelBuffer?
    private var enabled = false
    private var working = false
    private var generation: UInt64 = 0
    /// Used only by the caller of `apply`.
    private var schedule = SegmentationSchedule()
    private var lastError = 0.0
    private var usingNeuralEngine = false
    public let computeDeviceDescription: String

    public init() {
        request.qualityLevel = .balanced
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        var selectedDevice = "Vision automatic"
        if #available(macOS 15, *), let stages = try? request.supportedComputeStageDevices {
            for (stage, devices) in stages {
                if let neural = devices.first(where: {
                    if case .neuralEngine = $0 { return true }
                    return false
                }) {
                    request.setComputeDevice(neural, for: stage)
                    selectedDevice = "Apple Neural Engine"
                    usingNeuralEngine = true
                }
            }
        }
        computeDeviceDescription = selectedDevice
    }

    /// `radius` is in output pixels.
    public func apply(to input: CVPixelBuffer, transform: CameraTransform, radius: Double, renderer: FrameRenderer) throws -> CVPixelBuffer {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        enabled = true
        let currentMask = mask
        let shouldSubmit = !working && schedule.isDue(now: now)
        let frameGeneration = generation
        lock.unlock()

        // Vision needs the picture upright and framed as Mac apps see it, but not blurred.
        let (output, sharp) = try renderer.process(input, transform: transform,
                                                   blur: BackgroundBlur(mask: currentMask, radius: radius), keepSharp: shouldSubmit)
        if let pixel = sharp {
            schedule.submitted(now: now)
            lock.lock(); working = true; lock.unlock()
            worker.async { [self, pixel] in
                let result: CVPixelBuffer?
                do {
                    result = try segment(pixel)
                } catch {
                    if usingNeuralEngine && fallBackToCPU() {
                        NSLog("DroidDozeCam Neural Engine segmentation failed; retrying on CPU: %@", error.localizedDescription)
                        result = try? segment(pixel)
                    } else {
                        result = nil
                        let now = ProcessInfo.processInfo.systemUptime
                        if now - lastError > 5 {
                            NSLog("DroidDozeCam person segmentation failed: %@", error.localizedDescription)
                            lastError = now
                        }
                    }
                }
                lock.lock()
                if generation == frameGeneration && enabled { mask = result }
                working = false
                lock.unlock()
            }
        }
        return output
    }

    private func segment(_ pixel: CVPixelBuffer) throws -> CVPixelBuffer? {
        try VNImageRequestHandler(cvPixelBuffer: pixel, options: [:]).perform([request])
        return request.results?.first?.pixelBuffer
    }

    private func fallBackToCPU() -> Bool {
        guard #available(macOS 15, *), let stages = try? request.supportedComputeStageDevices else { return false }
        var selectedCPU = false
        for (stage, devices) in stages {
            if let cpu = devices.first(where: {
                if case .cpu = $0 { return true }
                return false
            }) {
                request.setComputeDevice(cpu, for: stage)
                selectedCPU = true
            }
        }
        if selectedCPU { usingNeuralEngine = false }
        return selectedCPU
    }

    public func disable() {
        lock.lock()
        if enabled {
            enabled = false
            mask = nil
            generation &+= 1
        }
        lock.unlock()
    }
}
