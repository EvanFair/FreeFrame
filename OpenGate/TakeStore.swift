import Foundation
import CoreGraphics
import Combine

/// The two shapes you can export an open gate take to.
enum OutputShape: String, Codable, CaseIterable, Identifiable {
    case horizontal
    case vertical

    var id: String { rawValue }

    /// Width divided by height.
    var aspect: CGFloat { self == .horizontal ? 16.0 / 9.0 : 9.0 / 16.0 }

    var label: String { self == .horizontal ? "16:9" : "9:16" }
}

/// How the phone was held when a take started, read from the motion sensors.
enum ShotOrientation: String, Codable {
    case landscape
    case portrait

    /// Sideways shots open on 16:9, upright shots on 9:16.
    var matchingShape: OutputShape { self == .landscape ? .horizontal : .vertical }

    var label: String { self == .landscape ? "sideways" : "upright" }

    /// From a capture rotation angle: 0 or 180 means the phone was sideways.
    init(captureAngle: CGFloat) {
        let a = ((Int(captureAngle.rounded()) % 360) + 360) % 360
        self = (a == 0 || a == 180) ? .landscape : .portrait
    }
}

/// Where the export frame sits inside the open gate picture.
/// Centre values go from 0 to 1 (top-left is 0,0). Zoom 1 is the biggest frame that fits.
struct Framing: Codable, Equatable {
    var centerX: Double = 0.5
    var centerY: Double = 0.5
    var zoom: Double = 1.0
}

/// A frame position at a moment in a video, for moves over time (like the Insta360 app).
struct Keyframe: Codable, Equatable, Identifiable {
    var time: Double
    var framing: Framing

    var id: Double { time }
}

/// The small record saved next to each take (Take_....json or Photo_....json).
/// New fields are optional so records from earlier betas still read.
struct TakeMeta: Codable, Equatable {
    var horizontal = Framing()
    var vertical = Framing()
    /// How the phone was held. nil for takes from beta 0.1.
    var orientation: ShotOrientation?
    /// The look chosen when it was shot. Applied when you export, so you can change it later.
    var look: String?
    /// Moves over time, one list per shape, sorted by time. Empty or nil means a still frame.
    var horizontalKeys: [Keyframe]?
    var verticalKeys: [Keyframe]?
    /// Clip name like A001C007, as on a cinema camera.
    var clipName: String?

    init(horizontal: Framing = Framing(), vertical: Framing = Framing(),
         orientation: ShotOrientation? = nil, look: String? = nil, clipName: String? = nil) {
        self.horizontal = horizontal
        self.vertical = vertical
        self.orientation = orientation
        self.look = look
        self.clipName = clipName
    }

    func framing(for shape: OutputShape) -> Framing {
        shape == .horizontal ? horizontal : vertical
    }

    mutating func setFraming(_ framing: Framing, for shape: OutputShape) {
        if shape == .horizontal { horizontal = framing } else { vertical = framing }
    }

    func keys(for shape: OutputShape) -> [Keyframe] {
        (shape == .horizontal ? horizontalKeys : verticalKeys) ?? []
    }

    mutating func setKeys(_ keys: [Keyframe], for shape: OutputShape) {
        let sorted = keys.sorted { $0.time < $1.time }
        if shape == .horizontal { horizontalKeys = sorted } else { verticalKeys = sorted }
    }

    /// The frame at a moment: eased between keyframes, or the still frame when there are none.
    func framing(for shape: OutputShape, at time: Double) -> Framing {
        Self.interpolate(keys(for: shape), at: time) ?? framing(for: shape)
    }

    static func interpolate(_ keys: [Keyframe], at time: Double) -> Framing? {
        guard let first = keys.first, let last = keys.last else { return nil }
        if time <= first.time { return first.framing }
        if time >= last.time { return last.framing }
        for i in 0..<(keys.count - 1) {
            let a = keys[i], b = keys[i + 1]
            guard time >= a.time, time <= b.time else { continue }
            let span = max(b.time - a.time, 0.0001)
            var t = (time - a.time) / span
            t = t * t * (3 - 2 * t)    // ease in and out
            return Framing(centerX: a.framing.centerX + (b.framing.centerX - a.framing.centerX) * t,
                           centerY: a.framing.centerY + (b.framing.centerY - a.framing.centerY) * t,
                           zoom: a.framing.zoom + (b.framing.zoom - a.framing.zoom) * t)
        }
        return last.framing
    }

    var lookID: String { look ?? LookEngine.naturalID }
}

enum TakeKind {
    case video
    case photo
}

/// One recorded open gate video or photo in the app's own folder.
struct Take: Identifiable, Hashable {
    let url: URL

    var id: URL { url }

    var kind: TakeKind { url.pathExtension.lowercased() == "mov" ? .video : .photo }

    var metaURL: URL { url.deletingPathExtension().appendingPathExtension("json") }

    var created: Date {
        (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date.distantPast
    }

    var fileSize: Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
}

/// Keeps the list of takes. Takes live in Documents/Takes, so nothing reaches
/// the camera roll until you export. They are also visible in the Files app.
final class TakeStore: ObservableObject {
    @Published private(set) var takes: [Take] = []

    static let mediaExtensions: Set<String> = ["mov", "heic", "jpg", "jpeg"]

    init() {
        reload()
    }

    static var folder: URL {
        let url = URL.documentsDirectory.appending(path: "Takes", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// A new, unique file name such as Take_2027-01-02_10-15-30.mov or Photo_..._123.heic
    static func newURL(prefix: String, ext: String) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss_SSS"
        return folder.appending(path: "\(prefix)_\(formatter.string(from: Date())).\(ext)")
    }

    static func newTakeURL() -> URL {
        newURL(prefix: "Take", ext: "mov")
    }

    /// Re-reads the folder. Newest takes come first.
    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: Self.folder, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey])) ?? []
        takes = files
            .filter { Self.mediaExtensions.contains($0.pathExtension.lowercased()) }
            .map { Take(url: $0) }
            .sorted { a, b in
                let da = a.created, db = b.created
                if da != db { return da > db }
                return a.url.lastPathComponent > b.url.lastPathComponent
            }
    }

    /// Called when a recording or photo finishes: writes its record (centred framing,
    /// how the phone was held, and the look).
    func addTake(at url: URL, meta: TakeMeta) {
        save(meta, for: Take(url: url))
        reload()
    }

    func meta(for take: Take) -> TakeMeta {
        guard let data = try? Data(contentsOf: take.metaURL),
              let meta = try? JSONDecoder().decode(TakeMeta.self, from: data) else {
            return TakeMeta()
        }
        return meta
    }

    func save(_ meta: TakeMeta, for take: Take) {
        guard let data = try? JSONEncoder().encode(meta) else { return }
        try? data.write(to: take.metaURL, options: .atomic)
    }

    func delete(_ take: Take) {
        try? FileManager.default.removeItem(at: take.url)
        try? FileManager.default.removeItem(at: take.metaURL)
        reload()
    }

    func delete(url: URL) {
        delete(Take(url: url))
    }

    /// Space used by all takes, in bytes.
    func totalBytes() -> Int64 {
        takes.reduce(0) { $0 + $1.fileSize }
    }
}
