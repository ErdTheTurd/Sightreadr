import SwiftUI

enum AppRoute: Hashable {
    case score(ScoreLibraryItem)
    case capture
}

struct ContentView: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(CaptureSession.self) private var captureSession

    private let library = ScoreLibrary.shared
    private let launch = LaunchConfiguration.current()

    @State private var path = NavigationPath()
    @State private var didApplyLaunchRoute = false

    var body: some View {
        NavigationStack(path: $path) {
            LibraryView(
                library: library,
                onSelectScore: { item in
                    path.append(AppRoute.score(item))
                },
                onOpenCapture: {
                    path.append(AppRoute.capture)
                }
            )
            .navigationDestination(for: AppRoute.self) { route in
                switch route {
                case .score(let item):
                    ScoreScreen(
                        item: item,
                        engine: engine,
                        autoplay: launch.autoplay && launch.scoreID == item.id,
                        demoChanges: launch.demoChanges && launch.scoreID == item.id,
                        initialTranspose: launch.scoreID == item.id ? launch.transpose : nil,
                        initialTempo: launch.scoreID == item.id ? launch.tempo : nil,
                        initialInstrumentName: launch.scoreID == item.id ? launch.instrumentName : nil
                    )
                case .capture:
                    CaptureView(
                        session: captureSession,
                        importLatestCount: launch.openCapture ? launch.importLatest : nil,
                        autoDownloadModels: launch.openCapture && launch.omrAutoDownload,
                        autoRead: launch.openCapture && launch.omrAutoRead
                    )
                }
            }
        }
        .tint(SightreadTheme.accent)
        .onAppear {
            applyLaunchRouteIfNeeded()
        }
    }

    private func applyLaunchRouteIfNeeded() {
        guard !didApplyLaunchRoute else { return }
        didApplyLaunchRoute = true

        if launch.openCapture {
            path.append(AppRoute.capture)
            return
        }

        if let id = launch.scoreID, let item = library.item(id: id) {
            path.append(AppRoute.score(item))
        }
    }
}

#Preview {
    ContentView()
        .environment(PlaybackEngine())
        .environment(CaptureSession())
        .environment(OMRModelStore())
}
