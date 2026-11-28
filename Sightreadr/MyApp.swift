import SwiftUI

@main
struct MyApp: App {
    @State private var engine = PlaybackEngine()
    @State private var captureSession = CaptureSession()
    @State private var modelStore = OMRModelStore()
    private let library = ScoreLibrary.shared

    init() {
        FontRegistry.registerBundledFonts()
        _ = library
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(engine)
                .environment(captureSession)
                .environment(modelStore)
        }
    }
}
