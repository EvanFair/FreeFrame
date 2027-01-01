import CoreImage
import Foundation
import simd

/// A colour look: a colour grade (built into a 3D LUT) plus optional film effects.
///
/// All built-in looks are our own, made from simple maths in this file.
/// You can also import standard .cube LUT files in Settings.
struct FilmLook: Identifiable, Equatable {
    let id: String
    let name: String
    /// One short line for the picker.
    let note: String
    /// 0...1 strengths for the film effects.
    var grain: Double = 0
    var vignette: Double = 0
    var bloom: Double = 0
    var halation: Double = 0
    /// The colour grade, in display (sRGB-encoded) values 0...1. nil means no grade.
    var grade: ((SIMD3<Float>) -> SIMD3<Float>)?
    /// For imported .cube files.
    var cubeFile: URL?

    static func == (lhs: FilmLook, rhs: FilmLook) -> Bool { lhs.id == rhs.id }

    /// Short name for small buttons.
    var shortName: String {
        name.components(separatedBy: " (").first ?? name
    }
}

/// Builds looks into Core Image filters. Safe to call from any thread.
final class LookEngine {
    static let shared = LookEngine()
    static let naturalID = "natural"

    private let lock = NSLock()
    private var cubes: [String: (size: Int, data: Data)] = [:]
    private var importedCache: [FilmLook]?
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private let cubeSize = 33

    // MARK: - The looks

    static let builtIn: [FilmLook] = [
        FilmLook(id: LookEngine.naturalID, name: "Natural (no look)", note: "Straight from the camera"),

        FilmLook(id: "rec709", name: "Rec.709 Standard",
                 note: "Clean standard video contrast",
                 grade: { input in
                     var c = Grade.sCurve(input, 0.22)
                     c = Grade.saturation(c, 1.04)
                     return c
                 }),

        FilmLook(id: "rangefinder", name: "Rangefinder Colour",
                 note: "Rich contrast, warm highlights, deep blacks",
                 grain: 0.18, vignette: 0.35,
                 grade: { input in
                     var c = Grade.sCurve(input, 0.45)
                     c = Grade.power(c, 1.06)
                     c = Grade.splitTone(c, shadows: SIMD3(-0.010, 0.000, 0.018), highlights: SIMD3(0.030, 0.012, -0.030))
                     c = Grade.saturation(c, 0.92)
                     return c
                 }),

        FilmLook(id: "rangefinderMono", name: "Rangefinder Mono",
                 note: "Punchy black and white with grain",
                 grain: 0.35, vignette: 0.4,
                 grade: { c in
                     let l = simd_dot(c, SIMD3<Float>(0.35, 0.55, 0.10))
                     var m = SIMD3<Float>(repeating: l)
                     m = Grade.sCurve(m, 0.6)
                     m = Grade.fade(m, 0.02)
                     return m
                 }),

        FilmLook(id: "disposable", name: "Disposable",
                 note: "Warm, faded, grainy, like a throwaway film camera",
                 grain: 0.55, vignette: 0.55, bloom: 0.3,
                 grade: { input in
                     var c = Grade.sCurve(input, 0.3)
                     c = Grade.fade(c, 0.06)
                     c = Grade.splitTone(c, shadows: SIMD3(-0.010, 0.020, 0.010), highlights: SIMD3(0.050, 0.025, -0.040))
                     c = Grade.saturation(c, 1.15)
                     return c
                 }),

        FilmLook(id: "softPrint", name: "Soft Print",
                 note: "Gentle contrast and warm skin, like colour print film",
                 grain: 0.2, vignette: 0.15,
                 grade: { input in
                     var c = Grade.sCurve(input, 0.1)
                     c = Grade.fade(c, 0.03)
                     c = c * SIMD3<Float>(1.03, 1.0, 0.96)
                     c = Grade.saturation(c, 0.9)
                     return c
                 }),

        FilmLook(id: "tungstenNight", name: "Tungsten Night",
                 note: "Cool night film with a red glow round lights",
                 grain: 0.3, vignette: 0.25, halation: 0.5,
                 grade: { input in
                     var c = input * SIMD3<Float>(0.94, 1.0, 1.06)
                     c = Grade.sCurve(c, 0.35)
                     c = Grade.splitTone(c, shadows: SIMD3(-0.020, 0.010, 0.030), highlights: SIMD3(0.020, 0.005, -0.010))
                     return c
                 }),

        FilmLook(id: "cineTeal", name: "Cine Teal",
                 note: "Teal shadows, warm highlights",
                 grain: 0.1, vignette: 0.2,
                 grade: { input in
                     var c = Grade.sCurve(input, 0.35)
                     c = Grade.splitTone(c, shadows: SIMD3(-0.030, 0.010, 0.040), highlights: SIMD3(0.040, 0.015, -0.030))
                     return c
                 }),

        FilmLook(id: "faded70s", name: "Faded 70s",
                 note: "Washed-out warm colour, soft highlights",
                 grain: 0.4, vignette: 0.3,
                 grade: { input in
                     var c = Grade.fade(input, 0.08)
                     c = c * 0.95
                     c = c * SIMD3<Float>(1.04, 1.01, 0.92)
                     c = Grade.saturation(c, 0.8)
                     return c
                 }),
    ]

    /// Built-in looks followed by imported .cube files.
    func allLooks() -> [FilmLook] {
        Self.builtIn + importedLooks()
    }

    func look(id: String) -> FilmLook? {
        allLooks().first { $0.id == id }
    }

    func name(for id: String) -> String {
        look(id: id)?.shortName ?? "Natural"
    }

    // MARK: - Imported .cube files

    static var lutFolder: URL {
        let url = URL.documentsDirectory.appending(path: "LUTs", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func importedLooks() -> [FilmLook] {
        lock.lock()
        defer { lock.unlock() }
        if let importedCache { return importedCache }
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.lutFolder, includingPropertiesForKeys: nil)) ?? []
        let looks = files
            .filter { $0.pathExtension.lowercased() == "cube" }
            .sorted { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
            .map { url in
                FilmLook(id: "cube:" + url.lastPathComponent,
                         name: url.deletingPathExtension().lastPathComponent,
                         note: "Imported LUT",
                         cubeFile: url)
            }
        importedCache = looks
        return looks
    }

    /// Copies a .cube file into the app after checking it reads. Returns the new look's id.
    func importCube(from source: URL) throws -> String {
        let accessing = source.startAccessingSecurityScopedResource()
        defer { if accessing { source.stopAccessingSecurityScopedResource() } }
        let text = try String(contentsOf: source, encoding: .utf8)
        _ = try Self.parseCube(text)
        let destination = Self.lutFolder.appending(path: source.lastPathComponent)
        try? FileManager.default.removeItem(at: destination)
        try text.write(to: destination, atomically: true, encoding: .utf8)
        lock.lock()
        importedCache = nil
        cubes["cube:" + destination.lastPathComponent] = nil
        lock.unlock()
        return "cube:" + destination.lastPathComponent
    }

    func deleteImported(_ look: FilmLook) {
        guard let file = look.cubeFile else { return }
        try? FileManager.default.removeItem(at: file)
        lock.lock()
        importedCache = nil
        cubes[look.id] = nil
        lock.unlock()
    }

    enum CubeError: LocalizedError {
        case unreadable
        var errorDescription: String? {
            "That file isn't a 3D .cube LUT this app can read (sizes 2 to 65)."
        }
    }

    /// Reads a standard .cube 3D LUT: red changes fastest, then green, then blue,
    /// which is the same order Core Image wants.
    static func parseCube(_ text: String) throws -> (size: Int, data: Data) {
        var size = 0
        var values: [Float] = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard let first = parts.first else { continue }
            let key = first.uppercased()
            if key == "LUT_3D_SIZE", parts.count > 1 {
                size = Int(parts[1]) ?? 0
                values.reserveCapacity(max(0, size * size * size * 4))
            } else if key == "LUT_1D_SIZE" {
                throw CubeError.unreadable
            } else if parts.count >= 3,
                      let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                values.append(r)
                values.append(g)
                values.append(b)
                values.append(1)
            }
        }
        guard size >= 2, size <= 65, values.count == size * size * size * 4 else {
            throw CubeError.unreadable
        }
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        return (size, data)
    }

    // MARK: - Applying a look

    private func cube(for look: FilmLook) -> (size: Int, data: Data)? {
        lock.lock()
        if let cached = cubes[look.id] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        var built: (size: Int, data: Data)?
        if let grade = look.grade {
            built = (size: cubeSize, data: Self.buildCube(size: cubeSize, grade: grade))
        } else if let file = look.cubeFile,
                  let text = try? String(contentsOf: file, encoding: .utf8),
                  let parsed = try? Self.parseCube(text) {
            built = parsed
        }
        if let built {
            lock.lock()
            cubes[look.id] = built
            lock.unlock()
        }
        return built
    }

    static func buildCube(size: Int, grade: (SIMD3<Float>) -> SIMD3<Float>) -> Data {
        var values: [Float] = []
        values.reserveCapacity(size * size * size * 4)
        let m = Float(size - 1)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let c = grade(SIMD3<Float>(Float(r) / m, Float(g) / m, Float(b) / m))
                    values.append(Grade.clamp01(c.x))
                    values.append(Grade.clamp01(c.y))
                    values.append(Grade.clamp01(c.z))
                    values.append(1)
                }
            }
        }
        return values.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Applies a look to an image whose extent starts at 0,0.
    /// `time` moves the grain so it dances in video. `grain` false turns grain off.
    func apply(lookID: String, to input: CIImage, time: Double, grain grainOn: Bool = true) -> CIImage {
        guard lookID != Self.naturalID, let look = self.look(id: lookID) else { return input }
        let extent = input.extent
        guard extent.width > 1, extent.height > 1, !extent.isInfinite else { return input }
        let minDim = min(extent.width, extent.height)
        var image = input

        if let cube = cube(for: look) {
            image = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
                "inputCubeDimension": cube.size,
                "inputCubeData": cube.data,
                "inputColorSpace": sRGB,
            ])
        }

        if look.halation > 0 {
            let a = CGFloat(look.halation)
            let glow = image
                .applyingFilter("CIColorMatrix", parameters: Self.lumaMatrix)
                .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.7])
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 0.9 * a, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0.25 * a, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0.08 * a, y: 0, z: 0, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                ])
                .clampedToExtent()
                .applyingGaussianBlur(sigma: Double(minDim * 0.012))
                .cropped(to: extent)
            image = glow.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: image])
        }

        if look.bloom > 0 {
            image = image.clampedToExtent()
                .applyingFilter("CIBloom", parameters: [
                    kCIInputRadiusKey: minDim * 0.02,
                    kCIInputIntensityKey: look.bloom,
                ])
                .cropped(to: extent)
        }

        if look.vignette > 0 {
            image = image.applyingFilter("CIVignette", parameters: [
                kCIInputIntensityKey: look.vignette * 1.2,
                kCIInputRadiusKey: 1.6,
            ])
        }

        if grainOn, look.grain > 0, let noise = CIFilter(name: "CIRandomGenerator")?.outputImage {
            let amount = CGFloat(look.grain * 0.14)
            let frame = Int((time * 24).rounded())
            let shift = CGFloat((frame * 137) % 4096)
            let grainScale = max(1, minDim / 1080 * 1.5)
            let gray = noise
                .transformed(by: CGAffineTransform(translationX: shift, y: shift * 0.61))
                .transformed(by: CGAffineTransform(scaleX: grainScale, y: grainScale))
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: amount, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: amount, y: 0, z: 0, w: 0),
                    "inputBVector": CIVector(x: amount, y: 0, z: 0, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                    "inputBiasVector": CIVector(x: 0.5 - amount / 2, y: 0.5 - amount / 2, z: 0.5 - amount / 2, w: 0),
                ])
                .cropped(to: extent)
            image = gray.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: image])
        }

        return image.cropped(to: extent)
    }

    /// Colour matrix that turns a picture into its brightness (grey).
    static let lumaMatrix: [String: Any] = [
        "inputRVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
        "inputGVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
        "inputBVector": CIVector(x: 0.2126, y: 0.7152, z: 0.0722, w: 0),
        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
    ]
}

// MARK: - Grade helpers (display values 0...1)

enum Grade {
    static func clamp01(_ v: Float) -> Float { min(max(v, 0), 1) }

    static func luma(_ c: SIMD3<Float>) -> Float {
        simd_dot(c, SIMD3<Float>(0.2126, 0.7152, 0.0722))
    }

    /// Mixes toward a smooth S curve. k 0 = no change, 1 = full S.
    static func sCurve(_ c: SIMD3<Float>, _ k: Float) -> SIMD3<Float> {
        func s(_ x: Float) -> Float {
            let x = clamp01(x)
            let smooth = x * x * (3 - 2 * x)
            return x + (smooth - x) * k
        }
        return SIMD3<Float>(s(c.x), s(c.y), s(c.z))
    }

    static func saturation(_ c: SIMD3<Float>, _ s: Float) -> SIMD3<Float> {
        let l = SIMD3<Float>(repeating: luma(c))
        return l + (c - l) * s
    }

    /// Lifts the blacks so they never go fully black.
    static func fade(_ c: SIMD3<Float>, _ amount: Float) -> SIMD3<Float> {
        SIMD3<Float>(repeating: amount) + c * (1 - amount)
    }

    static func power(_ c: SIMD3<Float>, _ p: Float) -> SIMD3<Float> {
        SIMD3<Float>(powf(clamp01(c.x), p), powf(clamp01(c.y), p), powf(clamp01(c.z), p))
    }

    /// Adds a colour to the shadows and another to the highlights.
    static func splitTone(_ c: SIMD3<Float>, shadows: SIMD3<Float>, highlights: SIMD3<Float>) -> SIMD3<Float> {
        let l = clamp01(luma(c))
        let shadowWeight = (1 - l) * (1 - l)
        let highlightWeight = l * l
        return c + shadows * shadowWeight + highlights * highlightWeight
    }
}
