import AVFoundation
import CoreImage
import ImageIO
import Photos
import UIKit

enum ExportError: LocalizedError {
    case noVideoTrack
    case cannotExport
    case cannotReadPhoto
    case photosNotAllowed

    var errorDescription: String? {
        switch self {
        case .noVideoTrack: return "This take has no video."
        case .cannotExport: return "This video can't be exported."
        case .cannotReadPhoto: return "This photo can't be read."
        case .photosNotAllowed: return "FreeFrame isn't allowed to add to Photos. Turn it on in Settings > FreeFrame > Photos."
        }
    }
}

/// Thread-safe holder for the look shown in the reframe player, so the look can
/// change without rebuilding the player.
final class LookBox {
    private let lock = NSLock()
    private var storedID = LookEngine.naturalID
    private var storedGrain = true

    var lookID: String {
        get { lock.lock(); defer { lock.unlock() }; return storedID }
        set { lock.lock(); storedID = newValue; lock.unlock() }
    }

    var grain: Bool {
        get { lock.lock(); defer { lock.unlock() }; return storedGrain }
        set { lock.lock(); storedGrain = newValue; lock.unlock() }
    }
}

/// Crops open gate takes to 16:9 or 9:16, applies the look, and saves videos to Photos.
enum VideoExporter {

    // MARK: - Frame maths (shared by the reframe screen and the export)

    /// The export box, with a top-left origin, inside a picture of size `frame`.
    /// Works in pixels or in screen points, because Framing is stored as fractions.
    /// A nil shape means the whole open gate picture.
    static func cropRect(frame: CGSize, shape: OutputShape?, framing: Framing) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return .zero }
        guard let shape else { return CGRect(origin: .zero, size: frame) }
        let aspect = shape.aspect
        var w: CGFloat
        var h: CGFloat
        if frame.width / frame.height > aspect {
            h = frame.height
            w = h * aspect
        } else {
            w = frame.width
            h = w / aspect
        }
        let zoom = CGFloat(min(4, max(1, framing.zoom)))
        w /= zoom
        h /= zoom
        var x = CGFloat(framing.centerX) * frame.width - w / 2
        var y = CGFloat(framing.centerY) * frame.height - h / 2
        x = min(max(0, x), frame.width - w)
        y = min(max(0, y), frame.height - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Keeps zoom in range and the box inside the picture.
    static func clamped(_ framing: Framing, frame: CGSize, shape: OutputShape) -> Framing {
        guard frame.width > 0, frame.height > 0 else { return framing }
        var f = framing
        f.zoom = min(4, max(1, f.zoom))
        let r = cropRect(frame: frame, shape: shape, framing: f)
        f.centerX = Double(r.midX / frame.width)
        f.centerY = Double(r.midY / frame.height)
        return f
    }

    /// The take's size as you see it (natural size with its rotation applied), and its rotation.
    static func videoInfo(of url: URL) async throws -> (display: CGSize, transform: CGAffineTransform) {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ExportError.noVideoTrack
        }
        let (naturalSize, transform) = try await track.load(.naturalSize, .preferredTransform)
        return (displaySize(naturalSize: naturalSize, transform: transform), transform)
    }

    static func displaySize(naturalSize: CGSize, transform: CGAffineTransform) -> CGSize {
        let r = CGRect(origin: .zero, size: naturalSize).applying(transform)
        return CGSize(width: abs(r.width), height: abs(r.height))
    }

    /// AVFoundation normally hands over frames already turned upright.
    /// If a frame still has the sensor's sideways shape, turn it here. Returns an
    /// image whose extent starts at 0,0.
    static func upright(_ source: CIImage, display: CGSize, transform: CGAffineTransform) -> CIImage {
        var image = source
        let frameIsLandscape = image.extent.width >= image.extent.height
        let displayIsLandscape = display.width >= display.height
        if frameIsLandscape != displayIsLandscape {
            image = image.oriented(orientation(for: transform))
        }
        let e = image.extent
        return image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
    }

    // MARK: - Reframe preview

    /// A video composition that shows the take's look while it plays.
    static func lookPreviewComposition(asset: AVAsset, display: CGSize, transform: CGAffineTransform,
                                       box: LookBox) -> AVVideoComposition {
        let composition = AVMutableVideoComposition(asset: asset) { request in
            let image = VideoExporter.upright(request.sourceImage, display: display, transform: transform)
            let output = LookEngine.shared.apply(lookID: box.lookID, to: image,
                                                 time: request.compositionTime.seconds, grain: box.grain)
            request.finish(with: output, context: nil)
        }
        composition.renderSize = CGSize(width: max(2, floor(display.width / 2) * 2),
                                        height: max(2, floor(display.height / 2) * 2))
        return composition
    }

    // MARK: - Export

    /// Renders a cropped copy of a take with its look into a temporary file and returns its URL.
    /// A nil shape keeps the whole open gate picture.
    static func exportCropped(take url: URL, shape: OutputShape?, framing: Framing, keys: [Keyframe] = [],
                              lookID: String, grain: Bool = true) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let (display, transform) = try await videoInfo(of: url)
        let moves = shape == nil ? [] : keys
        // The output size comes from the widest frame used, so zooming in never upscales past it.
        let widest = moves.map(\.framing).min(by: { $0.zoom < $1.zoom }) ?? framing
        let sizeCrop = cropRect(frame: display, shape: shape, framing: widest)
        // Video encoders want even pixel sizes.
        let outW = max(2, floor(sizeCrop.width / 2) * 2)
        let outH = max(2, floor(sizeCrop.height / 2) * 2)

        let composition = AVMutableVideoComposition(asset: asset) { request in
            let image = VideoExporter.upright(request.sourceImage, display: display, transform: transform)
            let e = image.extent
            // The frame for this moment: moving between keyframes, or still.
            let f = TakeMeta.interpolate(moves, at: request.compositionTime.seconds) ?? framing
            let crop = VideoExporter.cropRect(frame: display, shape: shape, framing: f)
            // The crop as fractions of the picture (top-left origin), so this works
            // whatever pixel size Core Image hands over.
            let nx = crop.minX / display.width
            let ny = crop.minY / display.height
            let nw = crop.width / display.width
            let nh = crop.height / display.height
            // Core Image's origin is bottom-left, so flip the y value.
            let rect = CGRect(x: nx * e.width,
                              y: (1 - ny - nh) * e.height,
                              width: nw * e.width,
                              height: nh * e.height)
            var output = image
                .cropped(to: rect)
                .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
                .transformed(by: CGAffineTransform(scaleX: outW / rect.width, y: outH / rect.height))
            let oe = output.extent
            output = output.transformed(by: CGAffineTransform(translationX: -oe.minX, y: -oe.minY))
            output = LookEngine.shared.apply(lookID: lookID, to: output,
                                             time: request.compositionTime.seconds, grain: grain)
            request.finish(with: output, context: nil)
        }
        composition.renderSize = CGSize(width: outW, height: outH)

        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHEVCHighestQuality)
                ?? AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw ExportError.cannotExport
        }
        session.videoComposition = composition
        let name = shape?.label.replacingOccurrences(of: ":", with: "x") ?? "4x3"
        let outURL = URL.temporaryDirectory.appending(path: "FreeFrame-\(name)-\(UUID().uuidString).mov")
        try await session.export(to: outURL, as: .mov)
        return outURL
    }

    /// Crops a take, applies its look and saves the result to Photos. Cleans up the temporary file.
    static func exportToPhotos(take url: URL, shape: OutputShape?, framing: Framing, keys: [Keyframe] = [],
                               lookID: String, grain: Bool = true) async throws {
        let tempURL = try await exportCropped(take: url, shape: shape, framing: framing, keys: keys,
                                              lookID: lookID, grain: grain)
        defer { try? FileManager.default.removeItem(at: tempURL) }
        try await saveToPhotos(tempURL)
    }

    /// The whole open gate picture to Photos: a straight copy with no look,
    /// or a new render when a look is chosen.
    static func saveOriginalToPhotos(take url: URL, lookID: String, grain: Bool = true) async throws {
        if lookID == LookEngine.naturalID {
            try await saveToPhotos(url)
        } else {
            try await exportToPhotos(take: url, shape: nil, framing: Framing(), lookID: lookID, grain: grain)
        }
    }

    /// Adds a video file to Photos (copies it; the original stays where it is).
    static func saveToPhotos(_ url: URL) async throws {
        try await requestPhotosAccess()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = false
            request.addResource(with: .video, fileURL: url, options: options)
        }
    }

    static func requestPhotosAccess() async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw ExportError.photosNotAllowed
        }
    }

    /// The Core Image orientation that turns a raw frame upright, from the track's rotation.
    private static func orientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
        let degrees = Int((atan2(t.b, t.a) * 180 / .pi).rounded())
        switch degrees {
        case 90: return .right
        case -90, 270: return .left
        case 180, -180: return .down
        default: return .up
        }
    }
}

/// Crops open gate photos to 16:9 or 9:16, applies the look, and saves them to Photos.
enum PhotoExporter {
    private static let context = CIContext()

    /// The photo the right way up, with its extent starting at 0,0.
    static func uprightImage(_ url: URL) -> CIImage? {
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else { return nil }
        let e = image.extent
        return image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
    }

    /// The photo's size as you see it.
    static func displaySize(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        // EXIF orientations 5 to 8 are turned a quarter, so width and height swap.
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// Crops and applies the look. A nil shape keeps the whole open gate picture.
    static func render(photo url: URL, shape: OutputShape?, framing: Framing,
                       lookID: String, grain: Bool = true) throws -> CIImage {
        guard let image = uprightImage(url) else { throw ExportError.cannotReadPhoto }
        let size = image.extent.size
        let crop = VideoExporter.cropRect(frame: size, shape: shape, framing: framing)
        // Core Image's origin is bottom-left, so flip the y value.
        let rect = CGRect(x: crop.minX, y: size.height - crop.maxY, width: crop.width, height: crop.height)
            .integral
            .intersection(image.extent)
        let cropped = image
            .cropped(to: rect)
            .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        return LookEngine.shared.apply(lookID: lookID, to: cropped, time: 0, grain: grain)
    }

    /// Saves a cropped, graded copy to Photos as HEIF (or JPEG if HEIF fails).
    static func exportToPhotos(photo url: URL, shape: OutputShape?, framing: Framing,
                               lookID: String, grain: Bool = true) async throws {
        let data: Data
        if shape == nil && lookID == LookEngine.naturalID {
            // Untouched original: copy the file as it is.
            data = try Data(contentsOf: url)
        } else {
            let image = try render(photo: url, shape: shape, framing: framing, lookID: lookID, grain: grain)
            let space = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            guard let encoded = context.heifRepresentation(of: image, format: .RGBA8, colorSpace: space, options: [:])
                    ?? context.jpegRepresentation(of: image, colorSpace: space, options: [:]) else {
                throw ExportError.cannotExport
            }
            data = encoded
        }
        try await VideoExporter.requestPhotosAccess()
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
        }
    }

    /// A small preview of the photo with a look, for the reframe screen.
    static func previewImage(photo url: URL, lookID: String, grain: Bool, maxSide: CGFloat = 1400) -> UIImage? {
        guard var image = uprightImage(url) else { return nil }
        let scale = min(1, maxSide / max(image.extent.width, image.extent.height))
        if scale < 1 {
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let e = image.extent
            image = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
        }
        image = LookEngine.shared.apply(lookID: lookID, to: image, time: 0, grain: grain)
        guard let cg = context.createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}
