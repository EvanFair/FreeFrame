import SwiftUI

/// The manual controls, one at a time so the screen stays simple.
enum ManualControl: String, CaseIterable, Identifiable {
    case iso, shutter, whiteBalance, focus, exposure

    var id: String { rawValue }

    var title: String {
        switch self {
        case .iso: return "ISO"
        case .shutter: return "SHUTTER"
        case .whiteBalance: return "WB"
        case .focus: return "FOCUS"
        case .exposure: return "EV"
        }
    }
}

/// Shutter speeds offered, in seconds. Only the ones the camera and frame rate allow are shown.
enum ShutterStops {
    static let all: [Double] = [
        1.0 / 24, 1.0 / 25, 1.0 / 30, 1.0 / 48, 1.0 / 50, 1.0 / 60, 1.0 / 96, 1.0 / 100,
        1.0 / 120, 1.0 / 125, 1.0 / 180, 1.0 / 250, 1.0 / 320, 1.0 / 500, 1.0 / 640,
        1.0 / 1000, 1.0 / 2000, 1.0 / 4000, 1.0 / 8000,
    ]

    static func available(_ limits: ControlLimits) -> [Double] {
        let stops = all.filter { $0 <= limits.maxShutter * 1.0001 && $0 >= limits.minShutter * 0.9999 }
        return stops.isEmpty ? [limits.maxShutter] : stops
    }

    static func label(_ seconds: Double) -> String {
        guard seconds > 0, seconds.isFinite else { return "–" }
        if seconds >= 0.5 { return String(format: "%.1fs", seconds) }
        return "1/\(Int((1 / seconds).rounded()))"
    }
}

/// White balance presets, in kelvin.
enum WhiteBalancePreset: CaseIterable, Identifiable {
    case tungsten, fluorescent, daylight, cloudy, shade

    var id: Self { self }

    var kelvin: Float {
        switch self {
        case .tungsten: return 3200
        case .fluorescent: return 4000
        case .daylight: return 5500
        case .cloudy: return 6500
        case .shade: return 7500
        }
    }

    var symbol: String {
        switch self {
        case .tungsten: return "lightbulb"
        case .fluorescent: return "light.panel"
        case .daylight: return "sun.max"
        case .cloudy: return "cloud"
        case .shade: return "building"
        }
    }
}

/// A row of small chips (AUTO, ISO, SHUTTER, WB, FOCUS, EV). Tap one to open its slider.
/// Yellow means that control is set by hand.
struct ManualControlsBar: View {
    @EnvironmentObject private var camera: CameraModel
    @Binding var open: ManualControl?

    var body: some View {
        VStack(spacing: 8) {
            if let open {
                ManualControlPanel(control: open)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip(title: "AUTO", value: nil, manual: false, selected: false) {
                        camera.resetAllToAuto()
                        withAnimation { open = nil }
                    }
                    ForEach(ManualControl.allCases) { control in
                        chip(title: control.title, value: value(for: control),
                             manual: isManual(control), selected: open == control) {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                open = (open == control) ? nil : control
                            }
                        }
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    private func isManual(_ control: ManualControl) -> Bool {
        switch control {
        case .iso, .shutter: return camera.exposureManual
        case .whiteBalance: return camera.whiteBalanceManual
        case .focus: return camera.focusManual
        case .exposure: return abs(camera.exposureBias) > 0.05
        }
    }

    private func value(for control: ManualControl) -> String {
        switch control {
        case .iso: return "\(Int(camera.iso.rounded()))"
        case .shutter: return ShutterStops.label(camera.shutterSeconds)
        case .whiteBalance: return "\(Int((camera.whiteBalanceKelvin / 100).rounded()) * 100)K"
        case .focus: return camera.focusManual ? String(format: "%.2f", camera.lensPosition) : "AF"
        case .exposure: return String(format: "%+.1f", camera.exposureBias)
        }
    }

    private func chip(title: String, value: String?, manual: Bool, selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(title)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                if let value {
                    Text(value)
                        .font(.caption.monospacedDigit().bold())
                        .foregroundStyle(manual ? Color.yellow : Color.white)
                }
            }
            .frame(minWidth: 50, minHeight: 34)
            .padding(.horizontal, 4)
            .background(selected ? Color.white.opacity(0.28) : Color.white.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }
}

/// One control's slider, with a button to put it back on auto.
struct ManualControlPanel: View {
    @EnvironmentObject private var camera: CameraModel
    let control: ManualControl

    @State private var value: Double = 0

    var body: some View {
        VStack(spacing: 6) {
            switch control {
            case .iso: isoPanel
            case .shutter: shutterPanel
            case .whiteBalance: whiteBalancePanel
            case .focus: focusPanel
            case .exposure: exposurePanel
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal)
        .onAppear { loadValue() }
        .onChange(of: control) { _, _ in loadValue() }
    }

    private func loadValue() {
        switch control {
        case .iso: value = log2(Double(max(camera.iso, camera.limits.minISO, 1)))
        case .shutter:
            let stops = ShutterStops.available(camera.limits)
            let index = stops.enumerated().min(by: { abs($0.element - camera.shutterSeconds) < abs($1.element - camera.shutterSeconds) })?.offset ?? 0
            value = Double(index)
        case .whiteBalance: value = Double(camera.whiteBalanceKelvin)
        case .focus: value = Double(camera.lensPosition)
        case .exposure: value = Double(camera.exposureBias)
        }
    }

    /// Only the finger on the slider changes the camera. Opening a panel just shows the value.
    private func userBinding(_ apply: @escaping (Double) -> Void) -> Binding<Double> {
        Binding(get: { value }, set: { newValue in
            value = newValue
            apply(newValue)
        })
    }

    private func autoButton(_ action: @escaping () -> Void) -> some View {
        Button("Auto", action: action)
            .font(.caption.bold())
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.15), in: Capsule())
            .buttonStyle(.plain)
    }

    private func header(_ text: String) -> some View {
        Text(text)
            .font(.caption.monospacedDigit().bold())
            .foregroundStyle(.yellow)
    }

    // MARK: ISO (slider in stops, so low values are easy to pick)

    private var isoPanel: some View {
        let low = log2(Double(max(camera.limits.minISO, 1)))
        let high = max(log2(Double(max(camera.limits.maxISO, 1))), low + 0.1)
        return VStack(spacing: 4) {
            HStack {
                header("ISO \(Int(pow(2, value).rounded()))")
                Spacer()
                autoButton { camera.setAutoExposure() }
            }
            Slider(value: userBinding { newValue in
                    camera.setManualExposure(iso: Float(pow(2, newValue)))
                }, in: low...high)
        }
    }

    // MARK: Shutter

    private var shutterPanel: some View {
        let stops = ShutterStops.available(camera.limits)
        let index = min(max(Int(value.rounded()), 0), stops.count - 1)
        return VStack(spacing: 4) {
            HStack(spacing: 8) {
                header("Shutter \(ShutterStops.label(stops[index]))")
                Spacer()
                Button("180°") {
                    camera.set180Shutter()
                }
                .font(.caption.bold())
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.yellow.opacity(0.25), in: Capsule())
                .buttonStyle(.plain)
                autoButton { camera.setAutoExposure() }
            }
            if stops.count > 1 {
                Slider(value: userBinding { newValue in
                        let i = min(max(Int(newValue.rounded()), 0), stops.count - 1)
                        camera.setManualExposure(shutter: stops[i])
                    }, in: 0...Double(stops.count - 1), step: 1)
            }
            Text("180° sets 1/\(2 * camera.limits.fps) for natural motion blur at \(camera.limits.fps) fps.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: White balance

    private var whiteBalancePanel: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                header("\(Int((value / 100).rounded()) * 100)K")
                Spacer()
                ForEach(WhiteBalancePreset.allCases) { preset in
                    Button {
                        value = Double(preset.kelvin)
                        camera.setWhiteBalance(kelvin: preset.kelvin)
                    } label: {
                        Image(systemName: preset.symbol)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                }
                autoButton { camera.setWhiteBalance(kelvin: nil) }
            }
            Slider(value: userBinding { newValue in
                    camera.setWhiteBalance(kelvin: Float(newValue))
                }, in: 2500...10000, step: 100)
        }
    }

    // MARK: Focus

    private var focusPanel: some View {
        VStack(spacing: 4) {
            HStack {
                header(camera.focusManual ? String(format: "Focus %.2f", value) : "Autofocus")
                Spacer()
                autoButton { camera.setFocus(position: nil) }
            }
            HStack {
                Image(systemName: "camera.macro").font(.caption)
                Slider(value: userBinding { newValue in
                        camera.setFocus(position: Float(newValue))
                    }, in: 0...1)
                Image(systemName: "mountain.2").font(.caption)
            }
        }
    }

    // MARK: Exposure compensation

    private var exposurePanel: some View {
        let low = Double(camera.limits.minBias)
        let high = max(Double(camera.limits.maxBias), low + 0.1)
        return VStack(spacing: 4) {
            HStack {
                header(String(format: "EV %+.1f", value))
                Spacer()
                Button("0") {
                    value = 0
                    camera.setExposureBias(0)
                }
                .font(.caption.bold())
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.15), in: Capsule())
                .buttonStyle(.plain)
            }
            Slider(value: userBinding { newValue in
                    camera.setExposureBias(Float(newValue))
                }, in: low...high, step: 0.1)
        }
    }
}
