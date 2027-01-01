import AVFoundation
import Combine
import SwiftUI
import UIKit

/// Reframe one video or photo: pick 16:9 or 9:16, drag and pinch the frame, pick a look,
/// then export to Photos. It opens on the shape that matches how you held the phone.
/// The app remembers one frame position per shape, and the look, for each take.
struct ReframeView: View {
    let take: Take

    @EnvironmentObject private var store: TakeStore
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @StateObject private var playback = PlaybackController()

    @State private var shape: OutputShape = .horizontal
    @State private var meta = TakeMeta()
    @State private var displaySize = CGSize(width: 3, height: 4)
    @State private var videoTransform = CGAffineTransform.identity
    @State private var photoPreview: UIImage?
    @State private var loaded = false
    @State private var dragStart: Framing?
    @State private var pinchStart: Framing?
    @State private var isExporting = false
    @State private var message: String?
    @State private var confirmDelete = false

    private var framing: Framing { meta.framing(for: shape) }
    private var isPhoto: Bool { take.kind == .photo }

    /// How it was held: from the saved record, or from the picture's shape for 0.1 takes.
    private var orientation: ShotOrientation {
        meta.orientation ?? (displaySize.width >= displaySize.height ? .landscape : .portrait)
    }

    var body: some View {
        VStack(spacing: 12) {
            Picker("Frame", selection: $shape) {
                ForEach(OutputShape.allCases) { s in
                    Text(s == orientation.matchingShape ? "\(s.label) · as shot" : s.label).tag(s)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)

            ZStack {
                if isPhoto {
                    if let photoPreview {
                        Image(uiImage: photoPreview)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Color.black
                    }
                } else {
                    PlayerView(player: playback.player)
                }
                CropOverlay(shape: shape, framing: framing)
                GeometryReader { geo in
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(cropGesture(in: geo.size))
                }
            }
            .aspectRatio(displaySize.width / displaySize.height, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Text("Shot \(orientation.label). Drag to move the frame, pinch to zoom in.")
                .font(.caption)
                .foregroundStyle(.secondary)

            lookPicker
            if !isPhoto { playbackBar }
            exportButtons
        }
        .padding(.vertical)
        .navigationTitle(take.created.formatted(date: .abbreviated, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
        .confirmationDialog(isPhoto ? "Delete this photo?" : "Delete this take?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                playback.player.pause()
                store.delete(take)
                dismiss()
            }
        } message: {
            Text("Anything you already exported stays in Photos.")
        }
        .overlay {
            if isExporting {
                ProgressView("Exporting…")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .alert(message ?? "", isPresented: Binding(get: { message != nil },
                                                   set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
        .task {
            guard !loaded else { return }
            loaded = true
            meta = store.meta(for: take)
            if isPhoto {
                if let size = PhotoExporter.displaySize(of: take.url) { displaySize = size }
                refreshPhotoPreview()
            } else if let info = try? await VideoExporter.videoInfo(of: take.url) {
                displaySize = info.display
                videoTransform = info.transform
                playback.load(take.url, lookID: meta.lookID, grain: settings.filmGrain,
                              display: info.display, transform: info.transform)
            }
            shape = orientation.matchingShape
        }
        .onDisappear {
            playback.player.pause()
            store.save(meta, for: take)
        }
    }

    // MARK: - Pieces

    private var lookPicker: some View {
        HStack {
            Image(systemName: "camera.filters")
            Picker("Look", selection: Binding(get: { meta.lookID },
                                              set: { newLook in
                                                  meta.look = newLook
                                                  store.save(meta, for: take)
                                                  lookChanged()
                                              })) {
                ForEach(LookEngine.shared.allLooks()) { look in
                    Text(look.shortName).tag(look.id)
                }
            }
            .pickerStyle(.menu)
            Spacer()
        }
        .padding(.horizontal)
    }

    private var playbackBar: some View {
        HStack(spacing: 12) {
            Button {
                playback.togglePlay()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 36)
            }
            Slider(value: Binding(get: { min(playback.current, playback.duration) },
                                  set: { playback.current = $0; playback.seek(to: $0) }),
                   in: 0...max(playback.duration, 0.1),
                   onEditingChanged: { playback.isScrubbing = $0 })
        }
        .padding(.horizontal)
    }

    private var exportButtons: some View {
        let first = orientation.matchingShape
        let second: OutputShape = first == .horizontal ? .vertical : .horizontal
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    export([first])
                } label: {
                    Label("Export \(first.label)", systemImage: first == .horizontal ? "rectangle" : "rectangle.portrait")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button {
                    export([second])
                } label: {
                    Label("Export \(second.label)", systemImage: second == .horizontal ? "rectangle" : "rectangle.portrait")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            HStack(spacing: 10) {
                Button {
                    export([first, second])
                } label: {
                    Text("Export both").frame(maxWidth: .infinity)
                }
                Button {
                    saveOriginal()
                } label: {
                    Text("Save full 4:3").frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
        }
        .disabled(isExporting)
        .padding(.horizontal)
    }

    // MARK: - Look

    private func lookChanged() {
        if isPhoto {
            refreshPhotoPreview()
        } else {
            playback.setLook(meta.lookID, grain: settings.filmGrain)
        }
    }

    private func refreshPhotoPreview() {
        let url = take.url
        let lookID = meta.lookID
        let grain = settings.filmGrain
        Task.detached(priority: .userInitiated) {
            let image = PhotoExporter.previewImage(photo: url, lookID: lookID, grain: grain)
            await MainActor.run { photoPreview = image }
        }
    }

    // MARK: - Gestures

    private func cropGesture(in size: CGSize) -> some Gesture {
        let drag = DragGesture(minimumDistance: 0)
            .onChanged { value in
                if dragStart == nil { dragStart = framing }
                guard let start = dragStart, size.width > 0, size.height > 0 else { return }
                var f = framing
                f.centerX = start.centerX + Double(value.translation.width / size.width)
                f.centerY = start.centerY + Double(value.translation.height / size.height)
                setFraming(f)
            }
            .onEnded { _ in
                dragStart = nil
                store.save(meta, for: take)
            }

        let pinch = MagnifyGesture()
            .onChanged { value in
                if pinchStart == nil { pinchStart = framing }
                guard let start = pinchStart else { return }
                var f = framing
                f.zoom = start.zoom * Double(value.magnification)
                setFraming(f)
            }
            .onEnded { _ in
                pinchStart = nil
                store.save(meta, for: take)
            }

        return drag.simultaneously(with: pinch)
    }

    private func setFraming(_ f: Framing) {
        meta.setFraming(VideoExporter.clamped(f, frame: displaySize, shape: shape), for: shape)
    }

    // MARK: - Export

    private func export(_ shapes: [OutputShape]) {
        store.save(meta, for: take)
        playback.player.pause()
        playback.isPlaying = false
        isExporting = true
        let url = take.url
        let currentMeta = meta
        let photo = isPhoto
        let grain = settings.filmGrain
        Task {
            do {
                for s in shapes {
                    if photo {
                        try await PhotoExporter.exportToPhotos(photo: url, shape: s, framing: currentMeta.framing(for: s),
                                                               lookID: currentMeta.lookID, grain: grain)
                    } else {
                        try await VideoExporter.exportToPhotos(take: url, shape: s, framing: currentMeta.framing(for: s),
                                                               lookID: currentMeta.lookID, grain: grain)
                    }
                }
                message = shapes.count > 1 ? "Both saved to Photos" : "Saved to Photos"
            } catch {
                message = "Export failed: \(error.localizedDescription)"
            }
            isExporting = false
        }
    }

    private func saveOriginal() {
        playback.player.pause()
        playback.isPlaying = false
        isExporting = true
        let url = take.url
        let lookID = meta.lookID
        let photo = isPhoto
        let grain = settings.filmGrain
        Task {
            do {
                if photo {
                    try await PhotoExporter.exportToPhotos(photo: url, shape: nil, framing: Framing(),
                                                           lookID: lookID, grain: grain)
                } else {
                    try await VideoExporter.saveOriginalToPhotos(take: url, lookID: lookID, grain: grain)
                }
                message = "Full 4:3 saved to Photos"
            } catch {
                message = "Couldn't save: \(error.localizedDescription)"
            }
            isExporting = false
        }
    }
}

// MARK: - Crop frame drawing

/// Dims everything outside the export frame and draws the frame with thirds lines.
struct CropOverlay: View {
    let shape: OutputShape
    let framing: Framing

    var body: some View {
        GeometryReader { geo in
            let rect = VideoExporter.cropRect(frame: geo.size, shape: shape, framing: framing)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.55)))
                    context.blendMode = .destinationOut
                    context.fill(Path(rect), with: .color(.black))
                }
                Path { p in
                    for i in 1...2 {
                        let x = rect.minX + rect.width * CGFloat(i) / 3
                        let y = rect.minY + rect.height * CGFloat(i) / 3
                        p.move(to: CGPoint(x: x, y: rect.minY)); p.addLine(to: CGPoint(x: x, y: rect.maxY))
                        p.move(to: CGPoint(x: rect.minX, y: y)); p.addLine(to: CGPoint(x: rect.maxX, y: y))
                    }
                }
                .stroke(Color.white.opacity(0.35), lineWidth: 0.5)
                Path(rect)
                    .stroke(Color.white, lineWidth: 2)
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Video playback

/// Plays a take on a loop, with a position for the scrubber, and shows its look.
final class PlaybackController: ObservableObject {
    let player = AVQueuePlayer()
    @Published var isPlaying = false
    @Published var current: Double = 0
    @Published var duration: Double = 1
    /// True while the finger is on the scrubber, so playback doesn't fight it.
    var isScrubbing = false

    private let lookBox = LookBox()
    private var looper: AVPlayerLooper?
    private var timeObserver: Any?
    private var url: URL?
    private var display = CGSize(width: 3, height: 4)
    private var transform = CGAffineTransform.identity
    /// True when the player item carries the look composition.
    private var hasLookComposition = false

    func load(_ url: URL, lookID: String, grain: Bool, display: CGSize, transform: CGAffineTransform) {
        self.url = url
        self.display = display
        self.transform = transform
        lookBox.lookID = lookID
        lookBox.grain = grain
        buildItem()
        if timeObserver == nil {
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10),
                                                          queue: .main) { [weak self] time in
                guard let self, !self.isScrubbing, time.seconds.isFinite else { return }
                self.current = time.seconds
            }
        }
    }

    /// Changes the look. Going to or from "Natural" rebuilds the player item;
    /// between two looks the running composition just reads the new one.
    func setLook(_ lookID: String, grain: Bool) {
        lookBox.lookID = lookID
        lookBox.grain = grain
        let needsComposition = lookID != LookEngine.naturalID
        if needsComposition != hasLookComposition {
            let time = player.currentTime()
            buildItem()
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        } else {
            // Redraws the paused frame with the new look.
            player.seek(to: player.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    private func buildItem() {
        guard let url else { return }
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        hasLookComposition = lookBox.lookID != LookEngine.naturalID
        if hasLookComposition {
            item.videoComposition = VideoExporter.lookPreviewComposition(asset: asset, display: display,
                                                                         transform: transform, box: lookBox)
        }
        looper = AVPlayerLooper(player: player, templateItem: item)
        if isPlaying { player.play() }
        Task { @MainActor in
            if let length = try? await asset.load(.duration), length.seconds.isFinite {
                self.duration = max(length.seconds, 0.1)
            }
        }
    }

    func togglePlay() {
        if isPlaying { player.pause() } else { player.play() }
        isPlaying.toggle()
    }

    func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    deinit {
        if let timeObserver { player.removeTimeObserver(timeObserver) }
    }
}

/// AVPlayerLayer wrapped for SwiftUI (no built-in controls, so our gestures work).
struct PlayerView: UIViewRepresentable {
    let player: AVPlayer

    final class PlayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.backgroundColor = .black
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PlayerUIView, context: Context) {}
}
