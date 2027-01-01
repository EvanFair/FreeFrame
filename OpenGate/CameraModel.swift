import AVFoundation
import Combine
import SwiftUI
import UIKit

/// One 4:3 size the camera offers, with the highest frame rate it can do at that size.
struct CaptureFormatOption: Identifiable, Hashable {
    let width: Int
    let height: Int
    let maxFPS: Int

    var id: String { "\(width)x\(height)" }
    var label: String { "\(width)×\(height), up to \(maxFPS) fps" }
    /// The HEVC and H.264 encoders top out near 8.9 million pixels a frame,
    /// so bigger 4:3 sizes (like 4032×3024) are photo sizes, not video sizes.
    var isSafeForVideo: Bool { width * height <= 8_912_896 }
}

/// The ranges the manual controls can use on the current camera and format.
struct ControlLimits: Equatable {
    var minISO: Float = 50
    var maxISO: Float = 1600
    /// Shutter times in seconds. The longest is capped at one frame.
    var minShutter: Double = 1.0 / 8000
    var maxShutter: Double = 1.0 / 30
    var minBias: Float = -3
    var maxBias: Float = 3
    var fps: Int = 30
}

/// Runs the camera: open gate (4:3) video and photos, saved into the app.
///
/// All AVCaptureSession work happens on `sessionQueue`, never on the main thread,
/// because starting and reconfiguring the camera can take a noticeable moment.
final class CameraModel: NSObject, ObservableObject {
    enum Lens: String {
        case wide
        case ultraWide
        case front
    }

    let session = AVCaptureSession()
    /// Draws the look and screen tools over the live preview.
    let frames = FrameRenderer()

    private let sessionQueue = DispatchQueue(label: "freeframe.camera.session")
    private let movieOutput = AVCaptureMovieFileOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private var videoInput: AVCaptureDeviceInput?     // session queue only
    private var audioInput: AVCaptureDeviceInput?     // session queue only
    private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
    private var rotationObservation: NSKeyValueObservation?
    private var isConfigured = false                  // session queue only
    /// The camera in use, for reading its live values on the main thread.
    private var activeDevice: AVCaptureDevice?
    private var readoutTimer: Timer?
    private var audioTimer: Timer?
    private var storageTimer: Timer?
    private var cancellables: Set<AnyCancellable> = []
    /// What to save with each photo, by its capture id. Main thread only.
    private var pendingPhotos: [Int64: (meta: TakeMeta, ext: String)] = [:]
    /// What to save with each video, by file. Main thread only.
    private var pendingVideos: [URL: TakeMeta] = [:]

    // MARK: State the screens show
    @Published var permissionDenied = false
    @Published var isRecording = false
    @Published var recordingStarted: Date?
    @Published var lens: Lens = .wide
    @Published var hasUltraWide = false
    @Published var hasFrontCamera = false
    @Published var hasTorch = false
    @Published var torchOn = false
    @Published var formatOptions: [CaptureFormatOption] = []
    @Published var activeFormatLabel = "Starting camera…"
    /// How the phone is held, as the capture rotation angle: 90 = upright portrait,
    /// 0 or 180 = sideways (landscape), 270 = upside down.
    @Published var captureAngle: CGFloat = 90
    @Published var exposureLocked = false
    @Published var statusMessage: String?
    /// Goes up after every reconfigure so the preview refreshes its rotation.
    @Published var configVersion = 0
    @Published var isSavingToPhotos = false
    /// Seconds left on the photo self-timer.
    @Published var countdown: Int?
    /// Briefly true when a photo is taken, to flash the screen.
    @Published var shutterBlink = false
    @Published var histogram: [Float] = []
    /// Zoom on the current lens (1 = no zoom). The screen shows it halved on the ultra wide.
    @Published var zoomFactor: CGFloat = 1
    @Published var maxZoom: CGFloat = 5
    /// Microphone level per channel, 0...1 (about -60 dB to 0 dB), and the recent peak.
    @Published var audioLevels: [Float] = []
    @Published var audioPeaks: [Float] = []
    /// Estimated recording time left on the phone, in minutes.
    @Published var minutesLeft: Int?

    // MARK: Manual controls (live values)
    @Published var iso: Float = 0
    @Published var shutterSeconds: Double = 0
    @Published var lensPosition: Float = 0
    @Published var whiteBalanceKelvin: Float = 5000
    @Published var exposureBias: Float = 0
    @Published var exposureManual = false
    @Published var focusManual = false
    @Published var whiteBalanceManual = false
    @Published var limits = ControlLimits()

    private let settings: AppSettings
    private let store: TakeStore

    var shotOrientation: ShotOrientation { ShotOrientation(captureAngle: captureAngle) }

    init(settings: AppSettings, store: TakeStore) {
        self.settings = settings
        self.store = store
        super.init()
        frames.onHistogram = { [weak self] bins in self?.histogram = bins }
        // Keep the live preview tools in step with Settings.
        settings.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.updateFrameOptions() }
            }
            .store(in: &cancellables)
        updateFrameOptions()
        readoutTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.readLiveValues()
        }
        audioTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            self?.readAudioLevels()
        }
        storageTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.updateStorage()
        }
        updateStorage()
    }

    // MARK: - Start / stop

    /// Asks for camera and microphone access (only the first time), then starts the camera.
    /// Safe to call again to resume.
    func start() {
        Task { @MainActor in
            let videoAllowed = await AVCaptureDevice.requestAccess(for: .video)
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            guard videoAllowed else {
                self.permissionDenied = true
                return
            }
            self.permissionDenied = false
            self.hasUltraWide = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back) != nil
            self.hasFrontCamera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front) != nil
            let config = self.settings.captureConfig
            let lens = self.lens
            let frameOptions = self.frames.options
            self.sessionQueue.async {
                if !self.isConfigured {
                    self.configure(lens: lens, config: config, frameOptions: frameOptions)
                    self.isConfigured = true
                }
                if !self.session.isRunning {
                    self.session.startRunning()
                }
            }
        }
    }

    /// Stops the camera while the library is open, to save battery.
    func pause() {
        torchOn = false
        sessionQueue.async {
            if self.session.isRunning && !self.movieOutput.isRecording {
                self.session.stopRunning()
            }
        }
    }

    /// Rebuilds the camera after settings change (resolution, frame rate, codec, stabilisation).
    func applySettings() {
        guard !isRecording else { return }
        let config = settings.captureConfig
        let lens = self.lens
        let frameOptions = frames.options
        sessionQueue.async {
            self.configure(lens: lens, config: config, frameOptions: frameOptions)
            self.isConfigured = true
        }
    }

    /// Switches between the 1× wide and 0.5× ultra wide back camera.
    func toggleBackLens() {
        guard lens != .front else { return }
        setLens(lens == .wide ? .ultraWide : .wide)
    }

    /// Switches between the back and the selfie camera.
    func toggleFrontCamera() {
        setLens(lens == .front ? .wide : .front)
    }

    private func setLens(_ newLens: Lens) {
        guard !isRecording, newLens != lens else { return }
        lens = newLens
        exposureLocked = false
        torchOn = false
        applySettings()
    }

    /// Tells the frame renderer what to draw, and turns frame processing on only when needed.
    func updateFrameOptions() {
        let opts = FrameOptions(lookID: settings.lookID,
                                grain: settings.filmGrain,
                                zebra: settings.zebra,
                                zebraLevel: settings.zebraLevel,
                                peaking: settings.focusPeaking,
                                histogram: settings.showHistogram)
        guard opts != frames.options else { return }
        frames.options = opts
        if !opts.changesPicture {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            frames.layer.isHidden = true
            frames.layer.contents = nil
            CATransaction.commit()
        }
        if !opts.histogram { histogram = [] }
        sessionQueue.async {
            self.frames.output.connection(with: .video)?.isEnabled = opts.needsFrames
        }
    }

    // MARK: - Session setup (session queue only)

    private func configure(lens: Lens, config: CaptureConfig, frameOptions: FrameOptions) {
        session.beginConfiguration()

        // 1. Camera input
        if let old = videoInput {
            session.removeInput(old)
            videoInput = nil
        }
        let device: AVCaptureDevice?
        switch lens {
        case .wide:
            device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .ultraWide:
            device = AVCaptureDevice.default(.builtInUltraWideCamera, for: .video, position: .back)
                ?? AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
        case .front:
            device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
        }
        guard let device,
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            post("Couldn't open the camera.")
            return
        }
        session.addInput(input)
        videoInput = input

        // 2. Microphone input (added once)
        if audioInput == nil,
           let mic = AVCaptureDevice.default(for: .audio),
           let micInput = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(micInput) {
            session.addInput(micInput)
            audioInput = micInput
        }

        // 3. Outputs (each added once): video file, photos, live frames for looks.
        if !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
        }
        if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }
        if !session.outputs.contains(frames.output), session.canAddOutput(frames.output) {
            session.addOutput(frames.output)
        }

        // 4. Open gate format: a 4:3 format. Setting activeFormat switches the
        //    session to "input priority", so the format we pick is the one recorded.
        let options = Self.formatOptions(for: device)
        let chosen = options.first(where: { $0.id == config.formatID })
            ?? options.first(where: { $0.isSafeForVideo && $0.maxFPS >= 30 })
            ?? options.first(where: { $0.isSafeForVideo })
            ?? options.first
        var label = "No 4:3 format found"
        var fps = 30
        if let chosen, let match = Self.format(for: chosen, fps: min(config.frameRate, chosen.maxFPS), on: device) {
            let (format, matchedFPS) = match
            fps = matchedFPS
            do {
                try device.lockForConfiguration()
                device.activeFormat = format
                let frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
                device.activeVideoMinFrameDuration = frameDuration
                device.activeVideoMaxFrameDuration = frameDuration
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                }
                device.setExposureTargetBias(0, completionHandler: nil)
                device.unlockForConfiguration()
                label = "\(chosen.width)×\(chosen.height) · \(fps) fps"
            } catch {
                label = "Camera busy, try again"
            }
        }

        // 5. Codec and stabilisation on the recording connection
        if let connection = movieOutput.connection(with: .video) {
            if connection.isVideoStabilizationSupported {
                let wanted: AVCaptureVideoStabilizationMode
                switch config.stabilisation {
                case .off: wanted = .off
                case .standard: wanted = .standard
                case .cinematic: wanted = .cinematic
                }
                if wanted == .off || device.activeFormat.isVideoStabilizationModeSupported(wanted) {
                    connection.preferredVideoStabilizationMode = wanted
                } else {
                    connection.preferredVideoStabilizationMode = .standard
                }
            }
            let codec: AVVideoCodecType =
                (config.useHEVC && movieOutput.availableVideoCodecTypes.contains(.hevc)) ? .hevc : .h264
            movieOutput.setOutputSettings([AVVideoCodecKey: codec], for: connection)
        }

        // 6. Live frames: upright (portrait, like the screen), mirrored for the selfie camera.
        if let connection = frames.output.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = (lens == .front)
            }
            connection.isEnabled = frameOptions.needsFrames
        }

        session.commitConfiguration()

        // 7. Photo size: the biggest this format allows. Set after the commit, once the
        //    photo output is connected to this camera, because an unsupported size crashes.
        if session.outputs.contains(photoOutput) {
            let photoSizes = device.activeFormat.supportedMaxPhotoDimensions
            if let biggest = photoSizes.max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
                photoOutput.maxPhotoDimensions = biggest
            }
        }

        let format = device.activeFormat
        let newLimits = ControlLimits(
            minISO: format.minISO,
            maxISO: format.maxISO,
            minShutter: format.minExposureDuration.seconds,
            maxShutter: min(format.maxExposureDuration.seconds, 1.0 / Double(max(fps, 1))),
            minBias: device.minExposureTargetBias,
            maxBias: device.maxExposureTargetBias,
            fps: fps)
        let torch = device.hasTorch && device.isTorchModeSupported(.on)
        let zoomTop = min(device.activeFormat.videoMaxZoomFactor, lens == .ultraWide ? 4 : 6)

        DispatchQueue.main.async {
            self.formatOptions = options
            self.activeFormatLabel = label
            self.activeDevice = device
            self.limits = newLimits
            self.hasTorch = torch
            self.torchOn = false
            self.exposureManual = false
            self.focusManual = false
            self.whiteBalanceManual = false
            self.zoomFactor = 1
            self.maxZoom = zoomTop
            self.observeRotation(of: device)
            self.updateStorage()
            if let zoom = self.pendingZoom {
                self.pendingZoom = nil
                self.setZoom(zoom, animated: true)
            }
            self.configVersion += 1
        }
    }

    /// Lists the 4:3 sizes the camera offers, biggest first.
    static func formatOptions(for device: AVCaptureDevice) -> [CaptureFormatOption] {
        var best: [String: CaptureFormatOption] = [:]
        for format in device.formats {
            let d = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let w = Int(d.width), h = Int(d.height)
            guard w >= 640, w * 3 == h * 4 else { continue }    // 4:3 only
            let fps = Int(format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0)
            guard fps >= 24 else { continue }
            let option = CaptureFormatOption(width: w, height: h, maxFPS: fps)
            if let existing = best[option.id], existing.maxFPS >= fps { continue }
            best[option.id] = option
        }
        return best.values.sorted { $0.width * $0.height > $1.width * $1.height }
    }

    /// Finds the actual device format for a size and frame rate.
    /// Prefers plain 8-bit video formats. Returns the frame rate that will be used.
    static func format(for option: CaptureFormatOption, fps: Int,
                       on device: AVCaptureDevice) -> (AVCaptureDevice.Format, Int)? {
        let sameSize = device.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return Int(d.width) == option.width && Int(d.height) == option.height
        }
        func supports(_ f: AVCaptureDevice.Format, _ fps: Int) -> Bool {
            f.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= Double(fps) && Double(fps) <= $0.maxFrameRate
            }
        }
        func isEightBit(_ f: AVCaptureDevice.Format) -> Bool {
            let sub = CMFormatDescriptionGetMediaSubType(f.formatDescription)
            return sub == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
                || sub == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
        if let f = sameSize.first(where: { isEightBit($0) && supports($0, fps) })
            ?? sameSize.first(where: { supports($0, fps) }) {
            return (f, fps)
        }
        // Asked-for rate not available at this size: fall back to the size's top rate.
        if let f = sameSize.first {
            let top = Int(f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30)
            return (f, top)
        }
        return nil
    }

    /// Tracks how the phone is held (Apple's motion-based rotation coordinator), so takes
    /// come out the right way up, the guides turn with the phone, and each take records
    /// whether it was shot sideways or upright. The screen itself stays in portrait.
    private func observeRotation(of device: AVCaptureDevice) {
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        rotationCoordinator = coordinator
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture,
                                                  options: [.initial, .new]) { [weak self] c, _ in
            let angle = c.videoRotationAngleForHorizonLevelCapture
            DispatchQueue.main.async { self?.captureAngle = angle }
        }
    }

    // MARK: - Shutter

    /// The record/shutter button, the volume buttons and the Camera Control all come here.
    func shutterPressed() {
        switch settings.captureMode {
        case .video: toggleRecording()
        case .photo: takePhoto()
        }
    }

    // MARK: - Video

    func toggleRecording() {
        if isRecording {
            sessionQueue.async { self.movieOutput.stopRecording() }
            return
        }
        guard !permissionDenied else { return }
        let angle = captureAngle
        let url = TakeStore.newTakeURL()
        pendingVideos[url] = TakeMeta(orientation: ShotOrientation(captureAngle: angle), look: settings.lookID,
                                      clipName: settings.takeClipName())
        sessionQueue.async {
            guard !self.movieOutput.isRecording,
                  let connection = self.movieOutput.connection(with: .video) else {
                self.post("The camera isn't ready yet.")
                return
            }
            // Saves the phone's orientation into the file (no re-encode needed).
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
        }
    }

    /// After a video: add it to the library, then do any "save straight to Photos" steps.
    private func finishTake(_ url: URL) {
        let meta = pendingVideos.removeValue(forKey: url)
            ?? TakeMeta(orientation: shotOrientation, look: settings.lookID)
        store.addTake(at: url, meta: meta)

        let shapes = settings.autoSaveShapes(for: meta.orientation ?? .landscape)
        let saveOpenGate = settings.autoSaveOpenGate
        let keepInLibrary = settings.keepInLibrary
        let lookID = meta.lookID
        let grain = settings.filmGrain
        guard saveOpenGate || !shapes.isEmpty else { return }

        isSavingToPhotos = true
        Task { @MainActor in
            do {
                if saveOpenGate {
                    try await VideoExporter.saveOriginalToPhotos(take: url, lookID: lookID, grain: grain)
                }
                for shape in shapes {
                    try await VideoExporter.exportToPhotos(take: url, shape: shape, framing: Framing(), lookID: lookID, grain: grain)
                }
                // Only remove the original once everything reached Photos.
                if !keepInLibrary {
                    self.store.delete(url: url)
                }
                self.statusMessage = "Saved to Photos"
            } catch {
                self.statusMessage = "Couldn't save to Photos: \(error.localizedDescription)"
            }
            self.isSavingToPhotos = false
        }
    }

    // MARK: - Photo

    func takePhoto() {
        guard !permissionDenied, countdown == nil, !isRecording else { return }
        let delay = settings.photoTimer
        guard delay > 0 else {
            capturePhotoNow()
            return
        }
        countdown = delay
        Task { @MainActor in
            for left in stride(from: delay, to: 0, by: -1) {
                self.countdown = left
                try? await Task.sleep(for: .seconds(1))
            }
            self.countdown = nil
            self.capturePhotoNow()
        }
    }

    private func capturePhotoNow() {
        let angle = captureAngle
        let meta = TakeMeta(orientation: ShotOrientation(captureAngle: angle), look: settings.lookID,
                            clipName: settings.takeClipName())
        let wantHEIF = settings.photoHEIF
        let flash = settings.flash
        sessionQueue.async {
            guard let connection = self.photoOutput.connection(with: .video) else {
                self.post("The camera isn't ready yet.")
                return
            }
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
            let useHEIF = wantHEIF && self.photoOutput.availablePhotoCodecTypes.contains(.hevc)
            let photoSettings = AVCapturePhotoSettings(format: [AVVideoCodecKey: useHEIF ? AVVideoCodecType.hevc : AVVideoCodecType.jpeg])
            let maxSize = self.photoOutput.maxPhotoDimensions
            if maxSize.width > 0 && maxSize.height > 0 {
                photoSettings.maxPhotoDimensions = maxSize
            }
            let flashMode: AVCaptureDevice.FlashMode
            switch flash {
            case .off: flashMode = .off
            case .auto: flashMode = .auto
            case .on: flashMode = .on
            }
            if self.photoOutput.supportedFlashModes.contains(flashMode) {
                photoSettings.flashMode = flashMode
            }
            let id = photoSettings.uniqueID
            let ext = useHEIF ? "heic" : "jpg"
            // Queued on main before the capture, so it is there when the photo comes back.
            DispatchQueue.main.async { self.pendingPhotos[id] = (meta: meta, ext: ext) }
            self.photoOutput.capturePhoto(with: photoSettings, delegate: self)
        }
    }

    private func finishPhoto(id: Int64, data: Data?, error: Error?) {
        guard let pending = pendingPhotos.removeValue(forKey: id) else { return }
        guard let data, error == nil else {
            statusMessage = "Photo failed: \(error?.localizedDescription ?? "no picture")"
            return
        }
        let url = TakeStore.newURL(prefix: "Photo", ext: pending.ext)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            statusMessage = "Couldn't save the photo: \(error.localizedDescription)"
            return
        }
        store.addTake(at: url, meta: pending.meta)

        let shapes = settings.autoSaveShapes(for: pending.meta.orientation ?? .portrait)
        let saveOpenGate = settings.autoSaveOpenGate
        let keepInLibrary = settings.keepInLibrary
        let lookID = pending.meta.lookID
        let grain = settings.filmGrain
        guard saveOpenGate || !shapes.isEmpty else { return }

        isSavingToPhotos = true
        Task { @MainActor in
            do {
                if saveOpenGate {
                    try await PhotoExporter.exportToPhotos(photo: url, shape: nil, framing: Framing(), lookID: lookID, grain: grain)
                }
                for shape in shapes {
                    try await PhotoExporter.exportToPhotos(photo: url, shape: shape, framing: Framing(), lookID: lookID, grain: grain)
                }
                if !keepInLibrary {
                    self.store.delete(url: url)
                }
                self.statusMessage = "Saved to Photos"
            } catch {
                self.statusMessage = "Couldn't save to Photos: \(error.localizedDescription)"
            }
            self.isSavingToPhotos = false
        }
    }

    // MARK: - Zoom, lenses and frame rate

    /// What the zoom buttons and readout show: 0.5 on the ultra wide, 1 and up on the wide.
    var displayZoom: CGFloat {
        lens == .ultraWide ? zoomFactor * 0.5 : zoomFactor
    }

    /// The .5, 1× and 2 buttons. 0.5 switches to the ultra wide; 1 and 2 use the wide camera.
    func selectZoomPreset(_ value: CGFloat) {
        if value < 1 {
            if lens != .ultraWide && hasUltraWide && !isRecording {
                setLens(.ultraWide)
            } else if lens == .ultraWide {
                setZoom(1)
            }
            return
        }
        if lens == .ultraWide {
            guard !isRecording else { return }
            pendingZoom = value
            setLens(.wide)
        } else {
            setZoom(value, animated: true)
        }
    }

    private var pendingZoom: CGFloat?

    /// Zoom on the current lens. Works while recording.
    func setZoom(_ factor: CGFloat, animated: Bool = false) {
        let f = min(max(factor, 1), maxZoom)
        zoomFactor = f
        sessionQueue.async {
            guard let device = self.videoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                let top = device.activeFormat.videoMaxZoomFactor
                if animated {
                    device.ramp(toVideoZoomFactor: min(f, top), withRate: 6)
                } else {
                    device.videoZoomFactor = min(f, top)
                }
                device.unlockForConfiguration()
            } catch {
                self.post("Couldn't zoom.")
            }
        }
    }

    /// The FPS value in the top bar.
    func setFrameRate(_ fps: Int) {
        guard !isRecording else { return }
        settings.frameRate = fps
        applySettings()
    }

    /// Touch and hold: focus and expose there, then lock both (AE/AF LOCK).
    func lockFocusAndExposure(at devicePoint: CGPoint) {
        exposureLocked = true
        exposureManual = false
        focusManual = false
        sessionQueue.async {
            guard let device = self.videoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus) {
                    device.focusPointOfInterest = devicePoint
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.autoExpose) {
                    device.exposurePointOfInterest = devicePoint
                    device.exposureMode = .autoExpose
                }
                device.unlockForConfiguration()
            } catch {
                self.post("Couldn't lock there.")
                return
            }
            // Give focus and exposure a moment to settle, then hold them.
            self.sessionQueue.asyncAfter(deadline: .now() + 0.7) {
                guard let device = self.videoInput?.device else { return }
                do {
                    try device.lockForConfiguration()
                    if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                    if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
                    device.unlockForConfiguration()
                } catch {
                    self.post("Couldn't lock there.")
                }
            }
        }
    }

    // MARK: - Audio meters and storage

    private func readAudioLevels() {
        guard settings.showAudioMeters, session.isRunning,
              let connection = movieOutput.connection(with: .audio) else {
            if !audioLevels.isEmpty { audioLevels = []; audioPeaks = [] }
            return
        }
        // -60 dB or quieter is empty, 0 dB is full.
        func scale(_ db: Float) -> Float { db.isFinite ? min(max((db + 60) / 60, 0), 1) : 0 }
        let channels = connection.audioChannels.prefix(2)
        let levels = channels.map { scale($0.averagePowerLevel) }
        let peaks = channels.map { scale($0.peakHoldLevel) }
        if levels != audioLevels { audioLevels = levels }
        if peaks != audioPeaks { audioPeaks = peaks }
    }

    /// Recording time left, from free space and a rough bit rate for the current format.
    func updateStorage() {
        let values = try? URL.documentsDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, free > 0 else {
            minutesLeft = nil
            return
        }
        let size = settings.formatID.split(separator: "x").compactMap { Double($0) }
        let pixels = size.count == 2 ? size[0] * size[1] : 1920 * 1440
        let bitsPerPixel = settings.useHEVC ? 0.11 : 0.2
        let bytesPerMinute = pixels * Double(max(settings.frameRate, 1)) * bitsPerPixel / 8 * 60
        minutesLeft = Int(Double(free) / max(bytesPerMinute, 1))
    }

    // MARK: - Torch

    func toggleTorch() {
        let on = !torchOn
        torchOn = on
        sessionQueue.async {
            guard let device = self.videoInput?.device, device.hasTorch else { return }
            do {
                try device.lockForConfiguration()
                if on, device.isTorchModeSupported(.on) {
                    try device.setTorchModeOn(level: AVCaptureDevice.maxAvailableTorchLevel)
                } else if device.isTorchModeSupported(.off) {
                    device.torchMode = .off
                }
                device.unlockForConfiguration()
            } catch {
                self.post("Couldn't change the light.")
            }
        }
    }

    // MARK: - Focus and exposure

    /// Tap to focus and expose at a point (device coordinates, 0...1).
    /// Turns manual focus back to auto; leaves manual ISO and shutter alone.
    func focus(at devicePoint: CGPoint) {
        exposureLocked = false
        focusManual = false
        let keepManualExposure = exposureManual
        sessionQueue.async {
            guard let device = self.videoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus) {
                    device.focusPointOfInterest = devicePoint
                    device.focusMode = .autoFocus
                }
                if !keepManualExposure,
                   device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.autoExpose) {
                    device.exposurePointOfInterest = devicePoint
                    device.exposureMode = .autoExpose
                }
                device.unlockForConfiguration()
            } catch {
                self.post("Couldn't focus there.")
            }
        }
    }

    /// Locks (or unlocks) focus and exposure, so they don't drift while filming.
    func toggleExposureLock() {
        let lock = !exposureLocked
        exposureLocked = lock
        exposureManual = false
        focusManual = false
        sessionQueue.async {
            guard let device = self.videoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if lock {
                    if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                    if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
                } else {
                    if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
                    if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
                }
                device.unlockForConfiguration()
            } catch {
                self.post("Couldn't change the lock.")
            }
        }
    }

    // MARK: - Manual controls

    /// Sets ISO and/or shutter by hand. Whatever isn't given keeps its current value.
    func setManualExposure(iso newISO: Float? = nil, shutter newShutter: Double? = nil) {
        exposureManual = true
        exposureLocked = false
        if let newISO { iso = newISO }
        if let newShutter { shutterSeconds = newShutter }
        sessionQueue.async {
            guard let device = self.videoInput?.device else { return }
            guard device.isExposureModeSupported(.custom) else {
                self.post("This camera can't set ISO and shutter by hand.")
                return
            }
            let format = device.activeFormat
            let isoValue = min(max(newISO ?? device.iso, format.minISO), format.maxISO)
            let longest = min(format.maxExposureDuration.seconds, device.activeVideoMaxFrameDuration.seconds)
            let wanted = newShutter ?? device.exposureDuration.seconds
            let seconds = min(max(wanted, format.minExposureDuration.seconds), longest)
            let duration = CMTime(seconds: seconds, preferredTimescale: 1_000_000)
            do {
                try device.lockForConfiguration()
                device.setExposureModeCustom(duration: duration, iso: isoValue, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                self.post("Couldn't set the exposure.")
            }
        }
    }

    /// 180° shutter: half the frame time, the classic film motion blur (1/48 at 24 fps, 1/60 at 30).
    func set180Shutter() {
        setManualExposure(shutter: 1.0 / Double(2 * max(limits.fps, 1)))
    }

    func setAutoExposure() {
        exposureManual = false
        exposureLocked = false
        sessionQueue.async {
            guard let device = self.videoInput?.device,
                  device.isExposureModeSupported(.continuousAutoExposure) else { return }
            do {
                try device.lockForConfiguration()
                device.exposureMode = .continuousAutoExposure
                device.unlockForConfiguration()
            } catch {
                self.post("Couldn't change the exposure.")
            }
        }
    }

    /// Exposure compensation (EV). Works in auto exposure.
    func setExposureBias(_ value: Float) {
        exposureBias = value
        sessionQueue.async {
            guard let device = self.videoInput?.device else { return }
            let v = min(max(value, device.minExposureTargetBias), device.maxExposureTargetBias)
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(v, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {
                self.post("Couldn't change the exposure.")
            }
        }
    }

    /// White balance in kelvin, or nil for auto.
    func setWhiteBalance(kelvin: Float?) {
        whiteBalanceManual = kelvin != nil
        if let kelvin { whiteBalanceKelvin = kelvin }
        sessionQueue.async {
            guard let device = self.videoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if let kelvin, device.isLockingWhiteBalanceWithCustomDeviceGainsSupported {
                    let values = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: kelvin, tint: 0)
                    var gains = device.deviceWhiteBalanceGains(for: values)
                    let top = device.maxWhiteBalanceGain
                    gains.redGain = min(max(gains.redGain, 1), top)
                    gains.greenGain = min(max(gains.greenGain, 1), top)
                    gains.blueGain = min(max(gains.blueGain, 1), top)
                    device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
                } else if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                }
                device.unlockForConfiguration()
            } catch {
                self.post("Couldn't change the white balance.")
            }
        }
    }

    /// Focus by hand, 0 (closest) to 1 (furthest), or nil for autofocus.
    func setFocus(position: Float?) {
        focusManual = position != nil
        exposureLocked = false
        if let position { lensPosition = position }
        sessionQueue.async {
            guard let device = self.videoInput?.device else { return }
            do {
                try device.lockForConfiguration()
                if let position, device.isLockingFocusWithCustomLensPositionSupported {
                    device.setFocusModeLocked(lensPosition: min(max(position, 0), 1), completionHandler: nil)
                } else if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                device.unlockForConfiguration()
            } catch {
                self.post("Couldn't change the focus.")
            }
        }
    }

    /// Everything back to automatic.
    func resetAllToAuto() {
        setAutoExposure()
        setExposureBias(0)
        setWhiteBalance(kelvin: nil)
        setFocus(position: nil)
    }

    /// Reads ISO, shutter, focus and white balance from the camera for the control chips.
    private func readLiveValues() {
        guard let device = activeDevice else { return }
        let newISO = device.iso
        let newShutter = device.exposureDuration.seconds
        let newLens = device.lensPosition
        let newBias = device.exposureTargetBias
        let newZoom = device.videoZoomFactor
        if abs(newZoom - zoomFactor) > 0.02 { zoomFactor = newZoom }
        if abs(newISO - iso) > 0.5 { iso = newISO }
        if newShutter.isFinite, abs(newShutter - shutterSeconds) > 0.00001 { shutterSeconds = newShutter }
        if abs(newLens - lensPosition) > 0.005 { lensPosition = newLens }
        if abs(newBias - exposureBias) > 0.01 { exposureBias = newBias }
        if !whiteBalanceManual {
            let kelvin = device.temperatureAndTintValues(for: device.deviceWhiteBalanceGains).temperature
            if kelvin.isFinite, abs(kelvin - whiteBalanceKelvin) > 50 { whiteBalanceKelvin = kelvin }
        }
    }

    private func post(_ message: String) {
        DispatchQueue.main.async { self.statusMessage = message }
    }
}

// MARK: - Recording callbacks

extension CameraModel: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async {
            self.isRecording = true
            self.recordingStarted = Date()
            UIApplication.shared.isIdleTimerDisabled = true
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection], error: Error?) {
        // An error can still leave a good file (for example when the phone runs low on space).
        var succeeded = true
        if let error = error as NSError? {
            succeeded = (error.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) ?? false
        }
        DispatchQueue.main.async {
            self.isRecording = false
            self.recordingStarted = nil
            UIApplication.shared.isIdleTimerDisabled = false
            if succeeded {
                self.finishTake(outputFileURL)
            } else {
                self.pendingVideos[outputFileURL] = nil
                try? FileManager.default.removeItem(at: outputFileURL)
                self.statusMessage = "Recording failed: \(error?.localizedDescription ?? "unknown error")"
            }
        }
    }
}

// MARK: - Photo callbacks

extension CameraModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput, willCapturePhotoFor resolvedSettings: AVCaptureResolvedPhotoSettings) {
        DispatchQueue.main.async {
            self.shutterBlink = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self.shutterBlink = false }
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = photo.fileDataRepresentation()
        let id = photo.resolvedSettings.uniqueID
        DispatchQueue.main.async {
            self.finishPhoto(id: id, data: data, error: error)
        }
    }
}
