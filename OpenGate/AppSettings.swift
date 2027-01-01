import Foundation
import Combine
import CoreGraphics

/// Photo or video on the camera screen.
enum CaptureMode: String, CaseIterable, Identifiable {
    case video
    case photo

    var id: String { rawValue }
    var label: String { self == .video ? "VIDEO" : "PHOTO" }
}

enum FlashSetting: String, CaseIterable, Identifiable {
    case off, auto, on

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .off: return "bolt.slash"
        case .auto: return "bolt.badge.automatic"
        case .on: return "bolt.fill"
        }
    }
}

enum StabilisationSetting: String, CaseIterable, Identifiable {
    case off, standard, cinematic

    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "Off"
        case .standard: return "Standard"
        case .cinematic: return "Cinematic (smoother, crops a little)"
        }
    }
}

/// An extra frame guide drawn in white, as on cinema cameras.
enum ExtraGuide: String, CaseIterable, Identifiable {
    case off, square, fourFive, scope

    var id: String { rawValue }
    var label: String {
        switch self {
        case .off: return "None"
        case .square: return "1:1"
        case .fourFive: return "4:5"
        case .scope: return "2.39:1"
        }
    }
    /// Width divided by height, in the recorded picture.
    var aspect: CGFloat? {
        switch self {
        case .off: return nil
        case .square: return 1
        case .fourFive: return 4.0 / 5.0
        case .scope: return 2.39
        }
    }
}

/// User settings, saved in UserDefaults so they survive app restarts.
final class AppSettings: ObservableObject {
    // MARK: After each take ("save straight to format")
    /// Keep the open gate take in the in-app library. Forced on when nothing goes to Photos.
    @Published var keepInLibrary: Bool { didSet { Self.store(keepInLibrary, "keepInLibrary") } }
    @Published var autoSaveOpenGate: Bool { didSet { Self.store(autoSaveOpenGate, "autoSaveOpenGate") } }
    @Published var autoSaveHorizontal: Bool { didSet { Self.store(autoSaveHorizontal, "autoSaveHorizontal") } }
    @Published var autoSaveVertical: Bool { didSet { Self.store(autoSaveVertical, "autoSaveVertical") } }
    /// Save the shape that matches how the phone was held (sideways = 16:9, upright = 9:16).
    @Published var autoSaveMatching: Bool { didSet { Self.store(autoSaveMatching, "autoSaveMatching") } }

    // MARK: Camera screen
    @Published var captureMode: CaptureMode { didSet { Self.store(captureMode.rawValue, "captureMode") } }
    @Published var dimOutsideGuides: Bool { didSet { Self.store(dimOutsideGuides, "dimOutsideGuides") } }
    @Published var showGrid: Bool { didSet { Self.store(showGrid, "showGrid") } }
    @Published var showLevel: Bool { didSet { Self.store(showLevel, "showLevel") } }
    @Published var showHistogram: Bool { didSet { Self.store(showHistogram, "showHistogram") } }
    @Published var zebra: Bool { didSet { Self.store(zebra, "zebra") } }
    /// 0.90, 0.95 or 1.0 of full brightness.
    @Published var zebraLevel: Double { didSet { Self.store(zebraLevel, "zebraLevel") } }
    @Published var focusPeaking: Bool { didSet { Self.store(focusPeaking, "focusPeaking") } }
    @Published var showAudioMeters: Bool { didSet { Self.store(showAudioMeters, "showAudioMeters") } }
    @Published var extraGuide: ExtraGuide { didSet { Self.store(extraGuide.rawValue, "extraGuide") } }

    // MARK: Clip names (A001C001, like a cinema camera)
    @Published var reel: Int { didSet { Self.store(reel, "reel") } }
    @Published var nextClip: Int { didSet { Self.store(nextClip, "nextClip") } }

    // MARK: Look
    @Published var lookID: String { didSet { Self.store(lookID, "lookID") } }
    @Published var filmGrain: Bool { didSet { Self.store(filmGrain, "filmGrain") } }

    // MARK: Video
    /// "" means automatic: the largest 4:3 format the encoder can handle.
    @Published var formatID: String { didSet { Self.store(formatID, "formatID") } }
    @Published var frameRate: Int { didSet { Self.store(frameRate, "frameRate") } }
    @Published var useHEVC: Bool { didSet { Self.store(useHEVC, "useHEVC") } }
    @Published var stabilisation: StabilisationSetting { didSet { Self.store(stabilisation.rawValue, "stabilisationMode") } }

    // MARK: Photo
    @Published var photoHEIF: Bool { didSet { Self.store(photoHEIF, "photoHEIF") } }
    @Published var flash: FlashSetting { didSet { Self.store(flash.rawValue, "flash") } }
    /// Self-timer in seconds: 0, 3 or 10.
    @Published var photoTimer: Int { didSet { Self.store(photoTimer, "photoTimer") } }

    init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            "keepInLibrary": true,
            "autoSaveOpenGate": false,
            "autoSaveHorizontal": false,
            "autoSaveVertical": false,
            "autoSaveMatching": false,
            "captureMode": CaptureMode.video.rawValue,
            "dimOutsideGuides": false,
            "showGrid": false,
            "showLevel": true,
            "showHistogram": false,
            "zebra": false,
            "zebraLevel": 0.95,
            "focusPeaking": false,
            "showAudioMeters": true,
            "extraGuide": ExtraGuide.off.rawValue,
            "reel": 1,
            "nextClip": 1,
            "lookID": LookEngine.naturalID,
            "filmGrain": true,
            "formatID": "",
            "frameRate": 30,
            "useHEVC": true,
            "stabilisationMode": StabilisationSetting.standard.rawValue,
            "photoHEIF": true,
            "flash": FlashSetting.off.rawValue,
            "photoTimer": 0,
        ])
        keepInLibrary = d.bool(forKey: "keepInLibrary")
        autoSaveOpenGate = d.bool(forKey: "autoSaveOpenGate")
        autoSaveHorizontal = d.bool(forKey: "autoSaveHorizontal")
        autoSaveVertical = d.bool(forKey: "autoSaveVertical")
        autoSaveMatching = d.bool(forKey: "autoSaveMatching")
        captureMode = CaptureMode(rawValue: d.string(forKey: "captureMode") ?? "") ?? .video
        dimOutsideGuides = d.bool(forKey: "dimOutsideGuides")
        showGrid = d.bool(forKey: "showGrid")
        showLevel = d.bool(forKey: "showLevel")
        showHistogram = d.bool(forKey: "showHistogram")
        zebra = d.bool(forKey: "zebra")
        zebraLevel = d.double(forKey: "zebraLevel")
        focusPeaking = d.bool(forKey: "focusPeaking")
        showAudioMeters = d.bool(forKey: "showAudioMeters")
        extraGuide = ExtraGuide(rawValue: d.string(forKey: "extraGuide") ?? "") ?? .off
        reel = max(1, d.integer(forKey: "reel"))
        nextClip = max(1, d.integer(forKey: "nextClip"))
        lookID = d.string(forKey: "lookID") ?? LookEngine.naturalID
        filmGrain = d.bool(forKey: "filmGrain")
        formatID = d.string(forKey: "formatID") ?? ""
        frameRate = d.integer(forKey: "frameRate")
        useHEVC = d.bool(forKey: "useHEVC")
        stabilisation = StabilisationSetting(rawValue: d.string(forKey: "stabilisationMode") ?? "") ?? .standard
        photoHEIF = d.bool(forKey: "photoHEIF")
        flash = FlashSetting(rawValue: d.string(forKey: "flash") ?? "") ?? .off
        photoTimer = d.integer(forKey: "photoTimer")
    }

    /// The clip name for the next take, like A001C007. Counts up each time.
    func takeClipName() -> String {
        let name = String(format: "A%03dC%03d", reel, nextClip)
        nextClip += 1
        return name
    }

    var upcomingClipName: String { String(format: "A%03dC%03d", reel, nextClip) }

    /// True when at least one "save straight to Photos" option is on.
    var savesAnythingToPhotos: Bool {
        autoSaveOpenGate || autoSaveHorizontal || autoSaveVertical || autoSaveMatching
    }

    /// The shapes to save straight to Photos after a take held this way.
    func autoSaveShapes(for orientation: ShotOrientation) -> [OutputShape] {
        var shapes: [OutputShape] = []
        if autoSaveHorizontal || (autoSaveMatching && orientation == .landscape) { shapes.append(.horizontal) }
        if autoSaveVertical || (autoSaveMatching && orientation == .portrait) { shapes.append(.vertical) }
        return shapes
    }

    /// The parts of the settings the camera pipeline needs, copied so the
    /// background camera queue never reads this object directly.
    var captureConfig: CaptureConfig {
        CaptureConfig(formatID: formatID, frameRate: frameRate, useHEVC: useHEVC, stabilisation: stabilisation)
    }

    private static func store(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}

/// Snapshot of the capture settings, handed to the camera's background queue.
struct CaptureConfig {
    var formatID: String
    var frameRate: Int
    var useHEVC: Bool
    var stabilisation: StabilisationSetting
}
