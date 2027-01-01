import SwiftUI

/// Draws the 16:9 and 9:16 guide boxes over the open gate preview. Both are always on.
///
/// The screen stays in portrait. When the phone is held sideways, the recorded
/// picture is landscape, so a 16:9 box in the recording looks tall on the
/// portrait screen. `captureAngle` tells us which way the phone is held, and the
/// box that matches how you hold the phone is drawn stronger.
struct GuideOverlay: View {
    let dimOutside: Bool
    let showGrid: Bool
    let captureAngle: CGFloat
    var extra: ExtraGuide = .off

    /// Phone held sideways (capture angle 0 or 180).
    private var isSideways: Bool {
        ShotOrientation(captureAngle: captureAngle) == .landscape
    }

    /// Turns the labels so they read upright however the phone is held.
    private var labelRotation: Angle { .degrees(Double(90 - captureAngle)) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            // On screen, the boxes swap shape when the phone is sideways.
            let horizontalBox = Self.box(in: size, aspect: isSideways ? 9.0 / 16.0 : 16.0 / 9.0)
            let verticalBox = Self.box(in: size, aspect: isSideways ? 16.0 / 9.0 : 9.0 / 16.0)

            ZStack {
                if dimOutside {
                    Canvas { context, canvasSize in
                        context.fill(Path(CGRect(origin: .zero, size: canvasSize)), with: .color(.black.opacity(0.45)))
                        context.blendMode = .destinationOut
                        context.fill(Path(horizontalBox), with: .color(.black))
                        context.fill(Path(verticalBox), with: .color(.black))
                    }
                }

                if showGrid {
                    Path { p in
                        for i in 1...2 {
                            let x = size.width * CGFloat(i) / 3
                            let y = size.height * CGFloat(i) / 3
                            p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height))
                            p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y))
                        }
                    }
                    .stroke(Color.white.opacity(0.35), lineWidth: 0.5)
                }

                guideBox(horizontalBox, color: .yellow, label: "16:9", strong: isSideways)
                guideBox(verticalBox, color: .cyan, label: "9:16", strong: !isSideways)

                if let aspect = extra.aspect {
                    // The extra guide is set for the recorded picture, so it turns with the phone too.
                    let extraBox = Self.box(in: size, aspect: isSideways ? 1 / aspect : aspect)
                    Rectangle()
                        .stroke(Color.white.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        .frame(width: extraBox.width, height: extraBox.height)
                        .position(x: extraBox.midX, y: extraBox.midY)
                }
            }
            .frame(width: size.width, height: size.height)
        }
        .allowsHitTesting(false)
    }

    private func guideBox(_ rect: CGRect, color: Color, label: String, strong: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .stroke(color.opacity(strong ? 1 : 0.55), lineWidth: strong ? 2 : 1)
                .frame(width: rect.width, height: rect.height)
            Text(label)
                .font(.caption2.bold())
                .foregroundStyle(color.opacity(strong ? 1 : 0.7))
                .padding(3)
                .rotationEffect(labelRotation)
        }
        .frame(width: rect.width, height: rect.height, alignment: .topLeading)
        .position(x: rect.midX, y: rect.midY)
    }

    /// Biggest box of the given aspect (width / height) centred in `size`.
    static func box(in size: CGSize, aspect: CGFloat) -> CGRect {
        var w = size.width
        var h = w / aspect
        if h > size.height {
            h = size.height
            w = h * aspect
        }
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }
}

/// A line that shows the true horizon, green when the phone is level.
struct LevelIndicator: View {
    @ObservedObject var level: MotionLevel

    var body: some View {
        Group {
            if !level.isFlat {
                let isLevel = abs(level.offLevel) < 1
                ZStack {
                    Capsule()
                        .fill(isLevel ? Color.green : Color.white.opacity(0.85))
                        .frame(width: 110, height: isLevel ? 3 : 2)
                        .rotationEffect(.degrees(-level.rollDegrees))
                    Circle()
                        .stroke(isLevel ? Color.green : Color.white.opacity(0.6), lineWidth: 1)
                        .frame(width: 10, height: 10)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// A small brightness histogram: left is shadows, right is highlights.
struct HistogramView: View {
    let bins: [Float]

    var body: some View {
        Canvas { context, size in
            guard !bins.isEmpty else { return }
            let barWidth = size.width / CGFloat(bins.count)
            var path = Path()
            for (i, value) in bins.enumerated() {
                let h = CGFloat(value) * size.height
                path.addRect(CGRect(x: CGFloat(i) * barWidth, y: size.height - h, width: barWidth, height: h))
            }
            context.fill(path, with: .color(.white.opacity(0.8)))
        }
        .frame(width: 96, height: 40)
        .padding(4)
        .background(Color.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
        .allowsHitTesting(false)
    }
}
