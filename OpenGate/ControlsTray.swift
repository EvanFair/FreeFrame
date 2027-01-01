import SwiftUI

/// The camera controls row, like the iPhone Camera app's: tap an icon to show its options.
enum TrayItem: String, CaseIterable, Identifiable {
    case light, look, exposure, focus, timing, assist, guide

    var id: String { rawValue }
}

struct ControlsTray: View {
    @EnvironmentObject private var camera: CameraModel
    @EnvironmentObject private var settings: AppSettings
    @Binding var selected: TrayItem?

    private var isPhoto: Bool { settings.captureMode == .photo }

    var body: some View {
        VStack(spacing: 8) {
            if let selected {
                options(for: selected)
                    .transition(.opacity)
            }
            HStack(spacing: 0) {
                ForEach(TrayItem.allCases) { item in
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) { selected = (selected == item) ? nil : item }
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: symbol(for: item))
                                .font(.system(size: 17))
                                .frame(height: 22)
                            Text(title(for: item))
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(isActive(item) ? Color.yellow : Color.white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(selected == item ? Color.white.opacity(0.18) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
        }
    }

    private func title(for item: TrayItem) -> String {
        switch item {
        case .light: return isPhoto ? "FLASH" : "TORCH"
        case .look: return "LOOK"
        case .exposure: return "EV"
        case .focus: return "FOCUS"
        case .timing: return isPhoto ? "TIMER" : "STABLE"
        case .assist: return "ASSIST"
        case .guide: return "GUIDE"
        }
    }

    private func symbol(for item: TrayItem) -> String {
        switch item {
        case .light: return isPhoto ? settings.flash.symbol : (camera.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
        case .look: return "camera.filters"
        case .exposure: return "plusminus.circle"
        case .focus: return "scope"
        case .timing: return isPhoto ? "timer" : "hand.raised"
        case .assist: return "waveform.path.ecg"
        case .guide: return "rectangle.dashed"
        }
    }

    /// Yellow when the control is doing something.
    private func isActive(_ item: TrayItem) -> Bool {
        switch item {
        case .light: return isPhoto ? settings.flash != .off : camera.torchOn
        case .look: return settings.lookID != LookEngine.naturalID
        case .exposure: return abs(camera.exposureBias) > 0.05
        case .focus: return camera.focusManual
        case .timing: return isPhoto ? settings.photoTimer > 0 : settings.stabilisation != .standard
        case .assist: return settings.zebra || settings.focusPeaking || settings.showHistogram
        case .guide: return settings.extraGuide != .off
        }
    }

    @ViewBuilder
    private func options(for item: TrayItem) -> some View {
        switch item {
        case .light:
            if isPhoto {
                choiceRow(FlashSetting.allCases.map { mode -> (String, Bool, () -> Void) in
                    (mode.rawValue.capitalized, mode == settings.flash, { settings.flash = mode })
                })
            } else if camera.hasTorch {
                choiceRow([("Off", !camera.torchOn, { if camera.torchOn { camera.toggleTorch() } }),
                           ("On", camera.torchOn, { if !camera.torchOn { camera.toggleTorch() } })])
            } else {
                note("This camera has no light.")
            }
        case .look:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LookEngine.shared.allLooks()) { look in
                        pill(look.shortName, on: settings.lookID == look.id) { settings.lookID = look.id }
                    }
                }
                .padding(.horizontal)
            }
        case .exposure:
            ManualControlPanel(control: .exposure)
        case .focus:
            ManualControlPanel(control: .focus)
        case .timing:
            if isPhoto {
                choiceRow([0, 3, 10].map { seconds -> (String, Bool, () -> Void) in
                    (seconds == 0 ? "Off" : "\(seconds)s", settings.photoTimer == seconds, { settings.photoTimer = seconds })
                })
            } else {
                choiceRow(StabilisationSetting.allCases.map { mode -> (String, Bool, () -> Void) in
                    (mode == .cinematic ? "Cinematic" : mode.label, settings.stabilisation == mode, {
                        guard !camera.isRecording else { return }
                        settings.stabilisation = mode
                        camera.applySettings()
                    })
                })
            }
        case .assist:
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    pill("Grid", on: settings.showGrid) { settings.showGrid.toggle() }
                    pill("Level", on: settings.showLevel) { settings.showLevel.toggle() }
                    pill("Histogram", on: settings.showHistogram) { settings.showHistogram.toggle() }
                    pill("Zebras", on: settings.zebra) { settings.zebra.toggle() }
                    pill("Peaking", on: settings.focusPeaking) { settings.focusPeaking.toggle() }
                    pill("Audio", on: settings.showAudioMeters) { settings.showAudioMeters.toggle() }
                }
                .padding(.horizontal)
            }
        case .guide:
            choiceRow(ExtraGuide.allCases.map { guide -> (String, Bool, () -> Void) in
                (guide.label, settings.extraGuide == guide, { settings.extraGuide = guide })
            })
        }
    }

    private func choiceRow(_ choices: [(String, Bool, () -> Void)]) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                pill(choice.0, on: choice.1, action: choice.2)
            }
        }
        .padding(.horizontal)
    }

    private func pill(_ text: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text)
                .font(.caption.bold())
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background(on ? Color.yellow : Color.white.opacity(0.14), in: Capsule())
                .foregroundStyle(on ? Color.black : Color.white)
        }
        .buttonStyle(.plain)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
    }
}
