import SwiftUI

/// The top bar, laid out like a cinema camera app: frame rate, shutter, ISO and white balance
/// you can tap to change, and a running timecode that turns red while recording.
struct HUDBar: View {
    @EnvironmentObject private var camera: CameraModel
    @EnvironmentObject private var settings: AppSettings
    @Binding var open: HUDItem?
    @Binding var showTray: Bool
    var onSettings: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 4) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showTray.toggle() }
                } label: {
                    Image(systemName: showTray ? "chevron.down.circle.fill" : "chevron.up.circle")
                        .font(.title3)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(showTray ? "Hide camera controls" : "Show camera controls")

                item(.fps, top: "FPS", value: "\(camera.limits.fps)", manual: false)
                item(.shutter, top: "SHUTTER", value: ShutterStops.label(camera.shutterSeconds), manual: camera.exposureManual)
                item(.iso, top: "ISO", value: "\(Int(camera.iso.rounded()))", manual: camera.exposureManual)
                item(.whiteBalance, top: "WB", value: "\(Int((camera.whiteBalanceKelvin / 100).rounded()) * 100)K",
                     manual: camera.whiteBalanceManual)

                Spacer(minLength: 2)
                Timecode(started: camera.recordingStarted, fps: camera.limits.fps)
                Spacer(minLength: 2)

                Button(action: onSettings) {
                    Image(systemName: "gearshape")
                        .frame(width: 36, height: 36)
                }
                .disabled(camera.isRecording)
                .accessibilityLabel("Settings")
            }
            HStack(spacing: 6) {
                Text(settings.upcomingClipName)
                Text("·")
                Text(camera.activeFormatLabel)
                if let minutes = camera.minutesLeft {
                    Text("·")
                    Text(Self.timeLeft(minutes))
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.top, 4)
    }

    private func item(_ id: HUDItem, top: String, value: String, manual: Bool) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.15)) { open = (open == id) ? nil : id }
        } label: {
            VStack(spacing: 0) {
                Text(top)
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.footnote.monospacedDigit().bold())
                    .foregroundStyle(manual ? Color.yellow : Color.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(minWidth: 44, minHeight: 36)
            .background(open == id ? Color.white.opacity(0.22) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .disabled(id == .fps && camera.isRecording)
    }

    static func timeLeft(_ minutes: Int) -> String {
        if minutes >= 600 { return "10h+ left" }
        if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m left" }
        return "\(minutes)m left"
    }
}

enum HUDItem: Equatable {
    case fps, shutter, iso, whiteBalance
}

/// Hours:minutes:seconds:frames, like a cinema camera. Red while recording.
struct Timecode: View {
    let started: Date?
    let fps: Int

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / Double(max(fps, 1)), paused: started == nil)) { context in
            let seconds = started.map { max(0, context.date.timeIntervalSince($0)) } ?? 0
            Text(Self.format(seconds, fps: fps))
                .font(.system(.footnote, design: .monospaced).bold())
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(started == nil ? Color.clear : Color.red, in: RoundedRectangle(cornerRadius: 5))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    static func format(_ seconds: Double, fps: Int) -> String {
        let whole = Int(seconds)
        let frames = Int((seconds - Double(whole)) * Double(max(fps, 1)))
        return String(format: "%02d:%02d:%02d:%02d", whole / 3600, (whole / 60) % 60, whole % 60, frames)
    }
}

/// The palette that opens under the top bar when you tap FPS, SHUTTER, ISO or WB.
struct HUDPalette: View {
    @EnvironmentObject private var camera: CameraModel
    let item: HUDItem

    var body: some View {
        switch item {
        case .fps:
            HStack(spacing: 8) {
                Text("Frame rate").font(.caption.bold()).foregroundStyle(.yellow)
                Spacer()
                ForEach([24, 25, 30, 60], id: \.self) { fps in
                    Button("\(fps)") { camera.setFrameRate(fps) }
                        .font(.footnote.bold())
                        .frame(width: 44, height: 34)
                        .background(camera.limits.fps == fps ? Color.yellow : Color.white.opacity(0.15),
                                    in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(camera.limits.fps == fps ? Color.black : Color.white)
                        .buttonStyle(.plain)
                }
            }
            .padding(10)
            .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)
        case .shutter:
            ManualControlPanel(control: .shutter)
        case .iso:
            ManualControlPanel(control: .iso)
        case .whiteBalance:
            ManualControlPanel(control: .whiteBalance)
        }
    }
}
