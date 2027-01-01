import Combine
import CoreMotion
import Foundation

/// Reads the phone's motion sensors (gyro and accelerometer) for the on-screen level.
final class MotionLevel: ObservableObject {
    /// How far the phone is turned clockwise from upright, in degrees (-180...180).
    @Published var rollDegrees: Double = 0
    /// True when the phone lies flat, so the level has nothing useful to show.
    @Published var isFlat = false

    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 15.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let g = motion?.gravity else { return }
            let flat = abs(g.z) > 0.9
            let roll = atan2(g.x, -g.y) * 180 / .pi
            if flat != self.isFlat { self.isFlat = flat }
            if abs(roll - self.rollDegrees) > 0.2 { self.rollDegrees = roll }
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
    }

    /// Degrees away from the nearest level position (upright or sideways).
    var offLevel: Double {
        rollDegrees - (rollDegrees / 90).rounded() * 90
    }
}
