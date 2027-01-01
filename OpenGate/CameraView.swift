import AVFoundation
import AVKit
import SwiftUI
import UIKit

/// The main screen: live open gate preview with guides, manual control chips,
/// photo/video switch, shutter, looks, library and settings.
struct CameraView: View {
    @EnvironmentObject private var camera: CameraModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: TakeStore

    @StateObject private var level = MotionLevel()
    @State private var showLibrary = false
    @State private var showSettings = false
    @State private var showLooks = false
    @State private var openControl: ManualControl?
    @State private var focusPoint: CGPoint?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if camera.permissionDenied {
                permissionMessage
            } else {
                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 0)
                    preview
                    Spacer(minLength: 4)
                    if showLooks {
                        lookStrip
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    } else {
                        ManualControlsBar(open: $openControl)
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
                        .padding(.top, 60)
                    Spacer()
                }
                .transition(.opacity)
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
                          overlayLayer: camera.frames.layer) { layerPoint, devicePoint in
                camera.focus(at: devicePoint)
                showFocusRing(at: layerPoint)
            }
            GuideOverlay(dimOutside: settings.dimOutsideGuides,
                         showGrid: settings.showGrid,
                         captureAngle: camera.captureAngle)
            if settings.showLevel {
                LevelIndicator(level: level)
            }
            if settings.showHistogram && !camera.histogram.isEmpty {
                VStack {
                    Spacer()
                    HStack {
                        HistogramView(bins: camera.histogram)
                        Spacer()
                    }
                }
                .padding(8)
                .allowsHitTesting(false)
            }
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
            if let focusPoint {
                Circle()
                    .stroke(Color.yellow, lineWidth: 1.5)
                    .frame(width: 70, height: 70)
                    .position(focusPoint)
                    .allowsHitTesting(false)
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipped()
    }

    // MARK: - Top bar: light, lens, selfie, lock, format, settings

    private var topBar: some View {
        HStack(spacing: 6) {
            lightButton
            if camera.hasUltraWide && camera.lens != .front {
                Button(camera.lens == .wide ? "1×" : "0.5×") {
                    camera.toggleBackLens()
                }
                .font(.footnote.bold())
                .frame(width: 44, height: 32)
                .background(Color.white.opacity(0.15), in: Capsule())
                .disabled(camera.isRecording)
            }
            if camera.hasFrontCamera {
                iconButton(camera.lens == .front ? "arrow.triangle.2.circlepath.camera.fill" : "arrow.triangle.2.circlepath.camera") {
                    camera.toggleFrontCamera()
                }
                .disabled(camera.isRecording)
            }
            Button {
                camera.toggleExposureLock()
            } label: {
                Image(systemName: camera.exposureLocked ? "lock.fill" : "lock.open")
                    .foregroundStyle(camera.exposureLocked ? Color.yellow : Color.white)
                    .frame(width: 36, height: 32)
            }
            Spacer(minLength: 4)
            if let started = camera.recordingStarted {
                Text(started, style: .timer)
                    .font(.callout.monospacedDigit().bold())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.red, in: Capsule())
            } else {
                HStack(spacing: 4) {
                    Image(systemName: camera.shotOrientation == .landscape ? "rectangle" : "rectangle.portrait")
                        .font(.caption2)
                    Text(camera.activeFormatLabel)
                        .font(.caption2.monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            iconButton("gearshape") { showSettings = true }
                .disabled(camera.isRecording)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.top, 8)
    }

    /// Torch in video mode, flash (off, auto, on) in photo mode.
    @ViewBuilder private var lightButton: some View {
        if settings.captureMode == .video {
            if camera.hasTorch {
                iconButton(camera.torchOn ? "flashlight.on.fill" : "flashlight.off.fill") {
                    camera.toggleTorch()
                }
                .foregroundStyle(camera.torchOn ? Color.yellow : Color.white)
            }
        } else {
            iconButton(settings.flash.symbol) {
                let all = FlashSetting.allCases
                let next = ((all.firstIndex(of: settings.flash) ?? 0) + 1) % all.count
                settings.flash = all[next]
            }
            .foregroundStyle(settings.flash == .off ? Color.white : Color.yellow)
        }
    }

    private func iconButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 36, height: 32)
        }
    }

    // MARK: - Looks

    private var lookStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(LookEngine.shared.allLooks()) { look in
                    Button {
                        settings.lookID = look.id
                    } label: {
                        Text(look.shortName)
                            .font(.caption.bold())
                            .lineLimit(1)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(settings.lookID == look.id ? Color.yellow : Color.white.opacity(0.14),
                                        in: Capsule())
                            .foregroundStyle(settings.lookID == look.id ? Color.black : Color.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
        .frame(height: 44)
    }

    // MARK: - Bottom: photo/video, library, shutter, looks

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
    }

    private var bottomBar: some View {
        HStack {
            Button {
                showLibrary = true
            } label: {
                Image(systemName: "photo.on.rectangle")
                    .font(.title2)
                    .frame(width: 60, height: 60)
            }
            .disabled(camera.isRecording)
            .overlay(alignment: .topTrailing) {
                if camera.isSavingToPhotos {
                    ProgressView().scaleEffect(0.7)
                }
            }

            Spacer()

            shutterButton

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showLooks.toggle()
                    openControl = nil
                }
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "camera.filters")
                        .font(.title3)
                    Text(showLooks ? "Controls" : "Looks")
                        .font(.caption2)
                }
                .foregroundStyle(settings.lookID == LookEngine.naturalID ? Color.white : Color.yellow)
                .frame(width: 60, height: 60)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.top, 6)
        .padding(.bottom, 16)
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

    private func showFocusRing(at point: CGPoint) {
        withAnimation { focusPoint = point }
        Task {
            try? await Task.sleep(for: .seconds(1))
            withAnimation { focusPoint = nil }
        }
    }
}

// MARK: - Live camera preview (UIKit layer wrapped for SwiftUI)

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
    /// Tap handler: (point on screen, point in camera coordinates 0...1).
    var onTap: (CGPoint, CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        view.layer.addSublayer(overlayLayer)
        view.overlayLayer = overlayLayer
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        view.addGestureRecognizer(tap)
        context.coordinator.onTap = onTap
        return view
    }

    func updateUIView(_ view: PreviewView, context: Context) {
        context.coordinator.onTap = onTap
        view.setNeedsLayout()
    }

    final class Coordinator: NSObject {
        var onTap: ((CGPoint, CGPoint) -> Void)?

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? PreviewView else { return }
            let point = gesture.location(in: view)
            let devicePoint = view.previewLayer.captureDevicePointConverted(fromLayerPoint: point)
            onTap?(point, devicePoint)
        }
    }
}
