import SwiftUI

@main
struct MyApp: App {
    @State private var engine = PlaybackEngine()
    @State private var captureSession = CaptureSession()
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
        }
    }
}
