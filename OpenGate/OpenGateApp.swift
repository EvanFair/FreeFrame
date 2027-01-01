import SwiftUI

/// App entry point. Builds the three shared objects once and hands them to every screen.
@main
struct OpenGateApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var store: TakeStore
    @StateObject private var camera: CameraModel

    init() {
        let settings = AppSettings()
        let store = TakeStore()
        _settings = StateObject(wrappedValue: settings)
        _store = StateObject(wrappedValue: store)
        _camera = StateObject(wrappedValue: CameraModel(settings: settings, store: store))
    }

    var body: some Scene {
        WindowGroup {
            CameraView()
                .environmentObject(settings)
                .environmentObject(store)
                .environmentObject(camera)
                .preferredColorScheme(.dark)
        }
    }
}
