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

    /// Our own looks, each modelled on the traits of a well-known film or cinema finish
    /// (the plan doc lists the inspiration and sources). No one else's LUT files are used.
    static let builtIn: [FilmLook] = [
        FilmLook(id: LookEngine.naturalID, name: "Natural (no look)", note: "Straight from the camera"),

        FilmLook(id: "rec709", name: "Rec.709 Standard",
                 note: "Clean standard video contrast",
                 grade: { input in
                     var c = Grade.sCurve(input, 0.22)
                     c = Grade.saturation(c, 1.04)
                     return c
                 }),

        // Cinema print finish: dense contrast, crushed blue-tinted shadows, warm highlights
        // with a soft roll-off, blues pushed to cyan, skin pushed to orange.
        FilmLook(id: "cinemaPrint", name: "Cinema Print",
                 note: "The dense, warm and teal finish of a film print in a cinema",
                 grain: 0.12,
                 grade: { input in
                     var c = Grade.sCurve(input, 0.55)
                     c = Grade.power(c, 1.08)
                     c = Grade.shoulder(c, 0.78)
                     c = Grade.splitTone(c, shadows: SIMD3(-0.015, 0.000, 0.030), highlights: SIMD3(0.035, 0.020, -0.030))
                     c = Grade.hueBand(c, center: 220, width: 55, shift: -18)
                     c = Grade.hueBand(c, center: 15, width: 30, shift: 8, sat: 1.05)
                     c = Grade.hueBand(c, center: 55, width: 25, shift: 0, sat: 1.1, value: 1.04)
                     c = Grade.saturation(c, 1.05)
                     return c
                 }),

        // Modern daylight motion picture negative: low contrast, long highlight latitude, natural colour.
        FilmLook(id: "daylightCine", name: "Daylight Cine",
                 note: "Soft, natural daylight film with long highlights",
                 grain: 0.15,
                 grade: { input in
                     var c = Grade.sCurve(input, 0.18)
                     c = Grade.fade(c, 0.015)
                     c = Grade.shoulder(c, 0.72)
                     c = c * SIMD3<Float>(1.02, 1.0, 0.98)
                     c = Grade.hueBand(c, center: 110, width: 40, shift: -6)
                     c = Grade.saturation(c, 0.97)
                     return c
                 }),

        // Fast tungsten film: cool cast in daylight, inky greens, cyan blues, warm reds,
        // and a red-orange glow round bright lights.
        FilmLook(id: "tungstenNight", name: "Tungsten Night",
                 note: "Night film: cool, inky greens, red glow round lights",
                 grain: 0.35, vignette: 0.2, bloom: 0.15, halation: 0.6,
                 grade: { input in
                     var c = input * SIMD3<Float>(0.92, 0.99, 1.08)
                     c = Grade.sCurve(c, 0.25)
                     c = Grade.hueBand(c, center: 120, width: 45, shift: 18, sat: 1.1, value: 0.88)
                     c = Grade.hueBand(c, center: 215, width: 45, shift: -12, sat: 1.1)
                     c = Grade.hueBand(c, center: 5, width: 30, shift: 4, sat: 1.15)
                     c = Grade.splitTone(c, shadows: SIMD3(-0.020, 0.010, 0.030), highlights: SIMD3(0.020, 0.005, -0.010))
                     return c
                 }),

        // Portrait colour negative: warm, creamy skin, gentle contrast, lots of highlight room, very fine grain.
        FilmLook(id: "portraitColour", name: "Portrait Colour",
                 note: "Warm, creamy skin and gentle contrast, like portrait film",
                 grain: 0.1, vignette: 0.1,
                 grade: { input in
                     var c = Grade.sCurve(input, 0.15)
                     c = Grade.shoulder(c, 0.7)
                     c = Grade.splitTone(c, shadows: SIMD3(0.000, 0.005, 0.010), highlights: SIMD3(0.030, 0.015, -0.020))
                     c = Grade.hueBand(c, center: 22, width: 28, shift: 3, sat: 0.95, value: 1.03)
                     c = Grade.hueBand(c, center: 120, width: 50, shift: 0, sat: 1.1)
                     c = Grade.hueBand(c, center: 210, width: 50, shift: 0, sat: 1.08)
                     c = Grade.saturation(c, 1.03)
                     return c
                 }),

        // Muted documentary slide look: low saturation, suppressed magenta, cool hard shadows.
        FilmLook(id: "mutedChrome", name: "Muted Chrome",
                 note: "Muted, cool documentary colour with firm shadows",
                 grain: 0.12, vignette: 0.1,
                 grade: { input in
                     var c = Grade.sCurve(input, 0.35)
                     c = Grade.power(c, 1.1)
                     c = Grade.hueBand(c, center: 300, width: 50, shift: 0, sat: 0.55)
                     c = Grade.hueBand(c, center: 0, width: 25, shift: 0, sat: 0.9, value: 0.95)
                     c = Grade.splitTone(c, shadows: SIMD3(-0.010, 0.000, 0.020), highlights: SIMD3(0.010, 0.010, 0.000))
                     c = Grade.saturation(c, 0.78)
                     return c
                 }),

        // A rangefinder maker's classic colour: rich contrast, warm highlights, deep blacks.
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

        // Classic 400-speed black and white: high contrast, deep blacks, fine distinct grain,
        // blues a little lighter than reds.
        FilmLook(id: "classicMono", name: "Classic Mono",
                 note: "Punchy black and white with deep blacks and grain",
                 grain: 0.4, vignette: 0.3,
                 grade: { c in
                     let l = simd_dot(c, SIMD3<Float>(0.25, 0.45, 0.30))
                     var m = SIMD3<Float>(repeating: l)
                     m = Grade.sCurve(m, 0.6)
                     m = Grade.power(m, 1.05)
                     return m
                 }),

        // Throwaway film camera: warm, faded blacks, green-tinted shadows, punchy colour, heavy grain.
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

        // Instant print: high contrast but soft colour, creamy highlights, cyan-green shadows.
        FilmLook(id: "instant", name: "Instant Print",
                 note: "Soft colour, creamy highlights, like an instant photo",
                 grain: 0.2, vignette: 0.45, bloom: 0.2,
                 grade: { input in
                     var c = Grade.sCurve(input, 0.45)
                     c = Grade.fade(c, 0.07)
                     c = Grade.splitTone(c, shadows: SIMD3(-0.020, 0.020, 0.020), highlights: SIMD3(0.030, 0.030, -0.020))
                     c = Grade.saturation(c, 0.75)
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

    /// Rolls off the highlights above `knee` so bright parts keep detail (a film shoulder).
    static func shoulder(_ c: SIMD3<Float>, _ knee: Float) -> SIMD3<Float> {
        let a = 0.4 / max(1 - knee, 0.01)
        func f(_ x: Float) -> Float {
            let x = clamp01(x)
            guard x > knee else { return x }
            let d = x - knee
            return knee + d - a * d * d
        }
        return SIMD3<Float>(f(c.x), f(c.y), f(c.z))
    }

    /// Hue in degrees (0...360), saturation and value (0...1).
    static func hsv(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let r = c.x, g = c.y, b = c.z
        let top = max(r, max(g, b)), low = min(r, min(g, b))
        let d = top - low
        var h: Float = 0
        if d > 0.00001 {
            if top == r {
                h = 60 * fmodf((g - b) / d, 6)
            } else if top == g {
                h = 60 * ((b - r) / d + 2)
            } else {
                h = 60 * ((r - g) / d + 4)
            }
        }
        if h < 0 { h += 360 }
        let s: Float = top > 0.00001 ? d / top : 0
        return SIMD3<Float>(h, s, top)
    }

    static func rgb(fromHSV v: SIMD3<Float>) -> SIMD3<Float> {
        let h = fmodf(v.x + 360, 360), s = v.y, value = v.z
        let chroma = value * s
        let hp = h / 60
        let x = chroma * (1 - abs(fmodf(hp, 2) - 1))
        let m = value - chroma
        let base: SIMD3<Float>
        switch Int(hp) {
        case 0: base = SIMD3<Float>(chroma, x, 0)
        case 1: base = SIMD3<Float>(x, chroma, 0)
        case 2: base = SIMD3<Float>(0, chroma, x)
        case 3: base = SIMD3<Float>(0, x, chroma)
        case 4: base = SIMD3<Float>(x, 0, chroma)
        default: base = SIMD3<Float>(chroma, 0, x)
        }
        return base + SIMD3<Float>(repeating: m)
    }

    /// Changes one band of colours: turns its hue by `shift` degrees and scales its
    /// saturation and brightness. Greys are left alone.
    static func hueBand(_ c: SIMD3<Float>, center: Float, width: Float, shift: Float,
                        sat: Float = 1, value: Float = 1) -> SIMD3<Float> {
        var v = hsv(c)
        var distance = abs(v.x - center)
        if distance > 180 { distance = 360 - distance }
        guard distance < width else { return c }
        let w = 1 - distance / width
        let weight = w * w * (3 - 2 * w) * min(v.y * 3, 1)
        v.x = fmodf(v.x + shift * weight + 360, 360)
        v.y = clamp01(v.y * (1 + (sat - 1) * weight))
        v.z = v.z * (1 + (value - 1) * weight)
        return rgb(fromHSV: v)
    }

    /// Adds a colour to the shadows and another to the highlights.
    static func splitTone(_ c: SIMD3<Float>, shadows: SIMD3<Float>, highlights: SIMD3<Float>) -> SIMD3<Float> {
        let l = clamp01(luma(c))
        let shadowWeight = (1 - l) * (1 - l)
        let highlightWeight = l * l
        return c + shadows * shadowWeight + highlights * highlightWeight
    }
}
