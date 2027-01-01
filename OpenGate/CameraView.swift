import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// The main screen. Top: a cinema-camera style bar (FPS, shutter, ISO, WB, timecode).
/// Middle: the open gate preview with guides; tap to focus, drag the sun up or down for
/// exposure, touch and hold for AE/AF LOCK, pinch or use .5 / 1× / 2 to zoom, swipe
/// sideways to switch between photo and video. Bottom: camera controls, modes, shutter.
struct CameraView: View {
    @EnvironmentObject private var camera: CameraModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: TakeStore

    @StateObject private var level = MotionLevel()
    @State private var showLibrary = false
    @State private var showSettings = false
    @State private var showTray = false
    @State private var trayItem: TrayItem?
    @State private var hudItem: HUDItem?
    @State private var focus = FocusBoxState()
    @State private var zoomReadout: CGFloat?
    @State private var lastThumbnail: UIImage?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if camera.permissionDenied {
                permissionMessage
            } else {
                VStack(spacing: 0) {
                    HUDBar(open: $hudItem, showTray: $showTray) { showSettings = true }
                    Spacer(minLength: 0)
                    preview
                        .overlay(alignment: .top) {
                            if let hudItem {
                                HUDPalette(item: hudItem)
                                    .padding(.top, 6)
                                    .transition(.opacity)
                            }
                        }
                    Spacer(minLength: 4)
                    if showTray {
                        ControlsTray(selected: $trayItem)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    modePicker
                        .padding(.top, 8)
                    bottomBar
                }
            }

            if let message = camera.statusMessage {
                VStack {
                    Text(message)
                        .font(.footnote)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 70)
                    Spacer()
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }

            if let countdown = camera.countdown {
                Text("\(countdown)")
                    .font(.system(size: 110, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(radius: 8)
                    .allowsHitTesting(false)
            }

            if camera.shutterBlink {
                Color.black.ignoresSafeArea().allowsHitTesting(false)
            }
        }
        .statusBarHidden()
        .onAppear {
            camera.start()
            level.start()
            refreshThumbnail()
        }
        .onDisappear { level.stop() }
        // Volume buttons (and the Camera Control button on newer phones) work as the shutter.
        .onCameraCaptureEvent { event in
            if event.phase == .ended { camera.shutterPressed() }
        }
        .onChange(of: camera.statusMessage) { _, message in
            guard message != nil else { return }
            Task {
                try? await Task.sleep(for: .seconds(3))
                withAnimation { camera.statusMessage = nil }
            }
        }
        .onChange(of: store.takes.first?.url) { _, _ in refreshThumbnail() }
        .onChange(of: showLibrary) { _, isOpen in
            if isOpen { camera.pause() }
        }
        .fullScreenCover(isPresented: $showLibrary, onDismiss: { camera.start() }) {
            LibraryView()
                .environmentObject(store)
                .environmentObject(settings)
        }
        .sheet(isPresented: $showSettings, onDismiss: { camera.applySettings() }) {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(camera)
                .environmentObject(store)
        }
    }

    // MARK: - Preview

    /// The preview is sized to exactly 3:4 (the open gate picture in portrait),
    /// so the guides line up with what gets recorded.
    private var preview: some View {
        ZStack {
            CameraPreview(session: camera.session, version: camera.configVersion,
                          overlayLayer: camera.frames.layer,
                          handlers: previewHandlers)
            GuideOverlay(dimOutside: settings.dimOutsideGuides,
                         showGrid: settings.showGrid,
                         captureAngle: camera.captureAngle,
                         extra: settings.extraGuide)
            if settings.showLevel {
                LevelIndicator(level: level)
            }
            FocusBoxView(state: focus, bias: camera.exposureBias)
            previewOverlays
            if settings.lookID != LookEngine.naturalID {
                VStack {
                    HStack {
                        Spacer()
                        Text(LookEngine.shared.name(for: settings.lookID))
                            .font(.caption2.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.5), in: Capsule())
                    }
                    Spacer()
                }
                .padding(8)
                .allowsHitTesting(false)
            }
            if let zoomReadout {
                Text(Self.zoomLabel(zoomReadout))
                    .font(.title3.monospacedDigit().bold())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .allowsHitTesting(false)
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipped()
    }

    /// AE/AF LOCK banner at the top, histogram and sound meters, and the zoom buttons.
    private var previewOverlays: some View {
        VStack {
            if camera.exposureLocked {
                Text("AE/AF LOCK")
                    .font(.caption.bold())
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.yellow, in: RoundedRectangle(cornerRadius: 4))
                    .padding(.top, 8)
                    .allowsHitTesting(false)
            }
            Spacer()
            HStack(alignment: .bottom) {
                if settings.showHistogram && !camera.histogram.isEmpty {
                    HistogramView(bins: camera.histogram)
                }
                Spacer()
                if settings.showAudioMeters && !camera.audioLevels.isEmpty {
                    AudioMeterView(levels: camera.audioLevels, peaks: camera.audioPeaks)
                }
            }
            .padding(.horizontal, 8)
            .allowsHitTesting(false)
            zoomButtons
                .padding(.bottom, 10)
        }
    }

    private var previewHandlers: PreviewHandlers {
        PreviewHandlers(
            tap: { layerPoint, devicePoint in
                hudItem = nil
                camera.focus(at: devicePoint)
                camera.setExposureBias(0)
                showFocusBox(at: layerPoint, locked: false)
            },
            longPress: { layerPoint, devicePoint in
                camera.lockFocusAndExposure(at: devicePoint)
                showFocusBox(at: layerPoint, locked: true)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            },
            exposureDrag: { dy, began in
                guard focus.point != nil else { return false }
                if began { focus.dragStartBias = camera.exposureBias }
                let low = max(camera.limits.minBias, -3)
                let high = min(camera.limits.maxBias, 3)
                let value = min(max(focus.dragStartBias - Float(dy) / 110, low), high)
                camera.setExposureBias((value * 10).rounded() / 10)
                focus.touched = Date()
                focus.dimmed = false
                keepFocusBox()
                return true
            },
            swipe: { left in
                guard !camera.isRecording, camera.countdown == nil else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    settings.captureMode = left ? .photo : .video
                }
            },
            pinch: { scale, began, ended in
                if began { focus.pinchStartZoom = camera.zoomFactor }
                camera.setZoom(focus.pinchStartZoom * scale)
                zoomReadout = camera.displayZoom
                if ended {
                    Task {
                        try? await Task.sleep(for: .seconds(1))
                        withAnimation { zoomReadout = nil }
                    }
                }
            })
    }

    // MARK: - Zoom buttons (.5, 1×, 2)

    private var zoomButtons: some View {
        HStack(spacing: 6) {
            if camera.hasUltraWide && camera.lens != .front {
                zoomButton(0.5)
            }
            if camera.lens != .front {
                zoomButton(1)
                zoomButton(2)
            }
        }
        .padding(4)
        .background(Color.black.opacity(camera.lens == .front ? 0 : 0.35), in: Capsule())
    }

    private func zoomButton(_ preset: CGFloat) -> some View {
        let current = camera.displayZoom
        // The button nearest the current zoom shows the exact value, like the iPhone's.
        let presets: [CGFloat] = [0.5, 1, 2]
        let nearest = presets.min(by: { abs($0 - current) < abs($1 - current) }) ?? 1
        let isCurrent = (preset == nearest) && (preset >= 1 ? current >= 1 : current < 1)
        let label = isCurrent ? Self.zoomLabel(current) : (preset == 0.5 ? ".5" : "\(Int(preset))")
        return Button {
            camera.selectZoomPreset(preset)
        } label: {
            Text(label)
                .font(.system(size: isCurrent ? 13 : 11, weight: .bold).monospacedDigit())
                .foregroundStyle(isCurrent ? Color.yellow : Color.white)
                .frame(width: isCurrent ? 40 : 32, height: isCurrent ? 40 : 32)
                .background(Color.black.opacity(0.5), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(camera.isRecording && (preset < 1) != (camera.lens == .ultraWide))
    }

    static func zoomLabel(_ value: CGFloat) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded < 1 { return String(format: ".%d×", Int((rounded * 10).rounded())) }
        if rounded == rounded.rounded() { return "\(Int(rounded))×" }
        return String(format: "%.1f×", Double(rounded))
    }

    // MARK: - Focus box

    private func showFocusBox(at point: CGPoint, locked: Bool) {
        withAnimation(.easeOut(duration: 0.15)) {
            focus.point = point
            focus.locked = locked
            focus.touched = Date()
            focus.dimmed = false
        }
        keepFocusBox()
    }

    /// Dims the box after a few quiet seconds and hides it after a few more, like the iPhone's.
    private func keepFocusBox() {
        let stamp = focus.touched
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard focus.touched == stamp else { return }
            withAnimation { focus.dimmed = true }
            try? await Task.sleep(for: .seconds(4))
            guard focus.touched == stamp, !focus.locked else { return }
            withAnimation { focus.point = nil }
        }
    }

    // MARK: - Modes and bottom bar

    private var modePicker: some View {
        HStack(spacing: 24) {
            ForEach(CaptureMode.allCases) { mode in
                Button(mode.label) {
                    withAnimation(.easeInOut(duration: 0.15)) { settings.captureMode = mode }
                }
                .font(.footnote.bold())
                .foregroundStyle(settings.captureMode == mode ? Color.yellow : Color.white.opacity(0.7))
                .disabled(camera.isRecording || camera.countdown != nil)
            }
        }
        .frame(height: 30)
    }

    private var bottomBar: some View {
        HStack {
            Button {
                showLibrary = true
            } label: {
                libraryThumb
            }
            .disabled(camera.isRecording)
            .overlay(alignment: .topTrailing) {
                if camera.isSavingToPhotos {
                    ProgressView().scaleEffect(0.7)
                }
            }
            .accessibilityLabel("Library")

            Spacer()

            shutterButton

            Spacer()

            Button {
                camera.toggleFrontCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.title2)
                    .frame(width: 52, height: 52)
                    .background(Color.white.opacity(0.15), in: Circle())
            }
            .disabled(camera.isRecording || !camera.hasFrontCamera)
            .accessibilityLabel(camera.lens == .front ? "Switch to the back camera" : "Switch to the selfie camera")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.top, 6)
        .padding(.bottom, 16)
    }

    private var libraryThumb: some View {
        ZStack {
            if let lastThumbnail {
                Image(uiImage: lastThumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "photo.on.rectangle")
                    .font(.title2)
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.6), lineWidth: 1))
    }

    private var shutterButton: some View {
        Button {
            camera.shutterPressed()
        } label: {
            ZStack {
                Circle()
                    .stroke(Color.white, lineWidth: 4)
                    .frame(width: 78, height: 78)
                if settings.captureMode == .photo {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 66, height: 66)
                } else {
                    RoundedRectangle(cornerRadius: camera.isRecording ? 8 : 33)
                        .fill(Color.red)
                        .frame(width: camera.isRecording ? 32 : 66, height: camera.isRecording ? 32 : 66)
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: camera.isRecording)
        .accessibilityLabel(settings.captureMode == .photo ? "Take photo"
                            : (camera.isRecording ? "Stop recording" : "Start recording"))
    }

    private var permissionMessage: some View {
        VStack(spacing: 16) {
            Image(systemName: "video.slash")
                .font(.largeTitle)
            Text("FreeFrame needs the camera to record.")
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .foregroundStyle(.white)
        .padding()
    }

    private func refreshThumbnail() {
        guard let take = store.takes.first else {
            lastThumbnail = nil
            return
        }
        Task {
            lastThumbnail = await Self.thumbnail(for: take)
        }
    }

    static func thumbnail(for take: Take) async -> UIImage? {
        if take.kind == .photo { return TakeThumbnail.photoThumbnail(take.url) }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: take.url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        guard let result = try? await generator.image(at: .zero) else { return nil }
        return UIImage(cgImage: result.image)
    }
}

// MARK: - Focus box with the exposure sun

struct FocusBoxState: Equatable {
    var point: CGPoint?
    var locked = false
    var dimmed = false
    var touched = Date()
    var dragStartBias: Float = 0
    var pinchStartZoom: CGFloat = 1
}

/// The yellow focus square with a sun beside it that moves with the exposure, like the iPhone's.
struct FocusBoxView: View {
    let state: FocusBoxState
    let bias: Float

    var body: some View {
        GeometryReader { geo in
            if let p = state.point {
                let size: CGFloat = state.locked ? 90 : 76
                let x = min(max(p.x, size / 2), geo.size.width - size / 2 - 26)
                let y = min(max(p.y, size / 2), geo.size.height - size / 2)
                // Up is brighter: the sun rides a short line beside the box.
                let offset = CGFloat(-bias) * size / 6
                ZStack {
                    Rectangle()
                        .stroke(Color.yellow, lineWidth: 1.2)
                        .frame(width: size, height: size)
                        .position(x: x, y: y)
                    Rectangle()
                        .fill(Color.yellow.opacity(0.7))
                        .frame(width: 1, height: size)
                        .position(x: x + size / 2 + 14, y: y)
                    Image(systemName: "sun.max.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.yellow)
                        .position(x: x + size / 2 + 14, y: y + offset)
                }
                .opacity(state.dimmed ? 0.45 : 1)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Two bars for the microphone, green to yellow to red, with a peak mark.
struct AudioMeterView: View {
    let levels: [Float]
    let peaks: [Float]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(levels.indices, id: \.self) { i in
                meter(level: levels[i], peak: i < peaks.count ? peaks[i] : 0)
            }
        }
        .frame(height: 70)
        .padding(4)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 5))
        .allowsHitTesting(false)
        .accessibilityLabel("Sound level")
    }

    private func meter(level: Float, peak: Float) -> some View {
        GeometryReader { geo in
            let h = geo.size.height
            ZStack(alignment: .bottom) {
                Rectangle().fill(Color.white.opacity(0.15))
                Rectangle()
                    .fill(LinearGradient(colors: [.green, .green, .yellow, .red],
                                         startPoint: .bottom, endPoint: .top))
                    .frame(height: h * CGFloat(level))
                Rectangle()
                    .fill(Color.white)
                    .frame(height: 2)
                    .offset(y: -h * CGFloat(peak) + 1)
            }
        }
        .frame(width: 6)
    }
}

// MARK: - Live camera preview (UIKit layer wrapped for SwiftUI)

/// What the preview's gestures do.
struct PreviewHandlers {
    /// (point on screen, point in camera coordinates 0...1)
    var tap: (CGPoint, CGPoint) -> Void
    var longPress: (CGPoint, CGPoint) -> Void
    /// Vertical drag in points since it began, and whether it just began.
    /// Returns false when there is no focus box, so the drag does nothing.
    var exposureDrag: (CGFloat, Bool) -> Bool
    /// true = swiped left.
    var swipe: (Bool) -> Void
    /// (scale since the pinch began, began, ended)
    var pinch: (CGFloat, Bool, Bool) -> Void
}

final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    /// The look / screen tools picture, drawn on top of the plain preview.
    var overlayLayer: CALayer?

    var previewLayer: AVCaptureVideoPreviewLayer {
        // Safe: layerClass above guarantees the type.
        layer as! AVCaptureVideoPreviewLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // The screen stays in portrait, so the preview is always turned to portrait (90°).
        if let connection = previewLayer.connection,
           connection.isVideoRotationAngleSupported(90),
           connection.videoRotationAngle != 90 {
            connection.videoRotationAngle = 90
        }
        if let overlayLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            overlayLayer.frame = bounds
            CATransaction.commit()
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    /// Changes after each camera reconfigure, which makes SwiftUI call updateUIView.
    let version: Int
    let overlayLayer: CALayer
    var handlers: PreviewHandlers

    func makeCoordinator() -> Coordinator { Coordinator(handlers: handlers) }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        view.layer.addSublayer(overlayLayer)
        view.overlayLayer = overlayLayer

        let c = context.coordinator
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tapped(_:)))
        let hold = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.held(_:)))
        hold.minimumPressDuration = 0.6
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.panned(_:)))
        pan.maximumNumberOfTouches = 1
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinched(_:)))
        tap.require(toFail: hold)
        let all: [UIGestureRecognizer] = [tap, hold, pan, pinch]
        for g in all {
            g.delegate = c
            view.addGestureRecognizer(g)
        }
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        context.coordinator.handlers = handlers
        view.setNeedsLayout()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var handlers: PreviewHandlers
        private var panIsExposure = false
        private var panDecided = false

        init(handlers: PreviewHandlers) {
            self.handlers = handlers
        }

        /// The touch on screen and the same spot in camera coordinates (0...1).
        private func points(_ gesture: UIGestureRecognizer) -> (screen: CGPoint, device: CGPoint)? {
            guard let view = gesture.view as? PreviewView else { return nil }
            let point = gesture.location(in: view)
            return (point, view.previewLayer.captureDevicePointConverted(fromLayerPoint: point))
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let p = points(gesture) else { return }
            handlers.tap(p.screen, p.device)
        }

        @objc func held(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began, let p = points(gesture) else { return }
            handlers.longPress(p.screen, p.device)
        }

        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            let t = gesture.translation(in: gesture.view)
            switch gesture.state {
            case .began:
                panDecided = false
                panIsExposure = false
            case .changed:
                if !panDecided, max(abs(t.x), abs(t.y)) > 8 {
                    panDecided = true
                    panIsExposure = abs(t.y) > abs(t.x) && handlers.exposureDrag(t.y, true)
                } else if panDecided && panIsExposure {
                    _ = handlers.exposureDrag(t.y, false)
                }
            case .ended:
                if panDecided && !panIsExposure && abs(t.x) > 60 && abs(t.x) > abs(t.y) {
                    handlers.swipe(t.x < 0)
                }
            default:
                break
            }
        }

        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began: handlers.pinch(gesture.scale, true, false)
            case .changed: handlers.pinch(gesture.scale, false, false)
            case .ended, .cancelled, .failed: handlers.pinch(gesture.scale, false, true)
            default: break
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Pinch and pan can run together; a tap still waits for the hold to fail.
            (gestureRecognizer is UIPinchGestureRecognizer) || (otherGestureRecognizer is UIPinchGestureRecognizer)
        }
    }
}
