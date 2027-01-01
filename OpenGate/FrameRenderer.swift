import AVFoundation
import CoreImage
import QuartzCore
import UIKit

/// What the live preview should draw on top of the plain camera picture.
struct FrameOptions: Equatable {
    var lookID = LookEngine.naturalID
    var grain = true
    var zebra = false
    var zebraLevel = 0.95
    var peaking = false
    var histogram = false

    /// Frames are only processed when something needs them, to save battery.
    var needsFrames: Bool { changesPicture || histogram }
    /// True when the processed picture replaces the plain preview.
    var changesPicture: Bool { lookID != LookEngine.naturalID || zebra || peaking }
}

/// Takes live frames from the camera, applies the look, zebras and focus peaking,
/// and draws them into `layer`, which sits on top of the normal camera preview.
/// The recording itself is never changed: looks are applied when you export.
final class FrameRenderer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let output = AVCaptureVideoDataOutput()
    let queue = DispatchQueue(label: "freeframe.camera.frames")
    let layer = CALayer()
    /// Called on the main thread with 64 brightness bins (0...1).
    var onHistogram: (([Float]) -> Void)?

    private let context = CIContext(options: [.cacheIntermediates: false])
    private let lock = NSLock()
    private var storedOptions = FrameOptions()
    private var frameCount = 0

    var options: FrameOptions {
        get { lock.lock(); defer { lock.unlock() }; return storedOptions }
        set { lock.lock(); storedOptions = newValue; lock.unlock() }
    }

    override init() {
        super.init()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        layer.contentsGravity = .resizeAspect
        layer.isHidden = true
        layer.masksToBounds = true
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let opts = options
        guard opts.needsFrames, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        frameCount += 1

        var image = CIImage(cvPixelBuffer: pixelBuffer)
        let scale = min(1, 1080 / max(image.extent.width, 1))
        if scale < 1 {
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let e = image.extent
        image = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))

        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
        if opts.lookID != LookEngine.naturalID {
            image = LookEngine.shared.apply(lookID: opts.lookID, to: image,
                                            time: time.isFinite ? time : 0, grain: opts.grain)
        }

        if opts.histogram, frameCount % 6 == 0 {
            let bins = histogram(of: image)
            DispatchQueue.main.async { self.onHistogram?(bins) }
        }

        guard opts.changesPicture else { return }
        if opts.peaking { image = peaking(on: image) }
        if opts.zebra { image = zebra(on: image, level: opts.zebraLevel) }

        guard let cgImage = context.createCGImage(image, from: image.extent) else { return }
        DispatchQueue.main.async {
            // A late frame must not show after the tools were turned off.
            guard self.options.changesPicture else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.layer.contents = cgImage
            self.layer.isHidden = false
            CATransaction.commit()
        }
    }

    // MARK: - Screen tools

    /// Diagonal stripes over the brightest parts, so you can see what will blow out.
    private func zebra(on image: CIImage, level: Double) -> CIImage {
        let e = image.extent
        // Core Image works in linear light, so convert the display level.
        let threshold = pow(level, 2.2) - 0.001
        let mask = image
            .applyingFilter("CIColorMatrix", parameters: LookEngine.lumaMatrix)
            .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": threshold])
        guard let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
            "inputColor0": CIColor(red: 1, green: 1, blue: 1),
            "inputColor1": CIColor(red: 0, green: 0, blue: 0),
            "inputWidth": 5,
            "inputSharpness": 1,
        ])?.outputImage else { return image }
        let diagonal = stripes
            .transformed(by: CGAffineTransform(rotationAngle: .pi / 4))
            .cropped(to: e)
        return diagonal.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,
            kCIInputMaskImageKey: mask,
        ])
    }

    /// Red outlines on the sharpest edges, to help focus by hand.
    private func peaking(on image: CIImage) -> CIImage {
        let e = image.extent
        let mask = image
            .applyingFilter("CIColorMatrix", parameters: LookEngine.lumaMatrix)
            .applyingFilter("CIEdges", parameters: [kCIInputIntensityKey: 6.0])
            .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.3])
            .cropped(to: e)
        let red = CIImage(color: CIColor(red: 1, green: 0.15, blue: 0.15)).cropped(to: e)
        return red.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: image,
            kCIInputMaskImageKey: mask,
        ])
    }

    /// 64 brightness bins of what you see, scaled so the tallest is 1.
    private func histogram(of image: CIImage) -> [Float] {
        let count = 64
        let small = image
            .transformed(by: CGAffineTransform(scaleX: 256 / max(image.extent.width, 1),
                                               y: 256 / max(image.extent.width, 1)))
            .applyingFilter("CILinearToSRGBToneCurve")
        let histogramImage = small.applyingFilter("CIAreaHistogram", parameters: [
            kCIInputExtentKey: CIVector(cgRect: small.extent),
            "inputCount": count,
            kCIInputScaleKey: 1,
        ])
        var buffer = [Float](repeating: 0, count: count * 4)
        buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            context.render(histogramImage, toBitmap: base, rowBytes: count * 4 * MemoryLayout<Float>.size,
                           bounds: CGRect(x: 0, y: 0, width: count, height: 1),
                           format: .RGBAf, colorSpace: nil)
        }
        var bins = [Float](repeating: 0, count: count)
        for i in 0..<count {
            bins[i] = 0.2126 * buffer[i * 4] + 0.7152 * buffer[i * 4 + 1] + 0.0722 * buffer[i * 4 + 2]
        }
        let top = bins.max() ?? 0
        return top > 0 ? bins.map { $0 / top } : bins
    }
}
