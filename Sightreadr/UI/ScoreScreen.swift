import SwiftUI

/// Adaptive score + controls layout for iPhone and wide dual-screen widths.
struct ScoreScreen: View {
    private let libraryItem: ScoreLibraryItem?
    private let memoryScore: Score?
    private let screenTitle: String

    @Bindable var engine: PlaybackEngine

    var autoplay: Bool = false
    var demoChanges: Bool = false
    var initialTranspose: Int? = nil
    var initialTempo: Double? = nil
    var initialInstrumentName: String? = nil

    @State private var loadError: String?
    @State private var didLoad = false
    @State private var didStartAutoplay = false
    @State private var didScheduleDemo = false

    init(
        item: ScoreLibraryItem,
        engine: PlaybackEngine,
        autoplay: Bool = false,
        demoChanges: Bool = false,
        initialTranspose: Int? = nil,
        initialTempo: Double? = nil,
        initialInstrumentName: String? = nil
    ) {
        self.libraryItem = item
        self.memoryScore = nil
        self.screenTitle = item.title
        self.engine = engine
        self.autoplay = autoplay
        self.demoChanges = demoChanges
        self.initialTranspose = initialTranspose
        self.initialTempo = initialTempo
        self.initialInstrumentName = initialInstrumentName
    }

    /// In-memory score (e.g. from OMR), playable like a library score.
    init(score: Score, engine: PlaybackEngine) {
        self.libraryItem = nil
        self.memoryScore = score
        self.screenTitle = score.title.isEmpty ? "Scanned score" : score.title
        self.engine = engine
    }

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 700
            Group {
                if let score = engine.score, isScoreReady {
                    if wide {
                        HStack(alignment: .top, spacing: 0) {
                            ScoreView(score: score, highlightedIDs: engine.currentNoteIDs)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                            Divider()

                            controlsColumn
                                .frame(width: 320)
                                .frame(maxHeight: .infinity)
                                .background(Color(.secondarySystemBackground))
                        }
                    } else {
                        VStack(spacing: 0) {
                            ScoreView(score: score, highlightedIDs: engine.currentNoteIDs)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)

                            Divider()

                            controlsColumn
                                .background(Color(.secondarySystemBackground))
                        }
                    }
                } else if let loadError {
                    ContentUnavailableView(
                        "Couldn't load score",
                        systemImage: "exclamationmark.triangle",
                        description: Text(loadError)
                    )
                } else {
                    ProgressView("Loading…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle(screenTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            let id = libraryItem?.id ?? "scanned"
            print("[Sightread] screen=score id=\(id)")
            loadScore()
            scheduleAutoplayIfNeeded()
            scheduleDemoIfNeeded()
        }
        .onDisappear {
            engine.stop()
        }
    }

    private var controlsColumn: some View {
        ScrollView {
            PlayerControls(engine: engine)
        }
    }

    /// True after this screen loads, or when an in-memory score is already in the engine
    /// (covers navigation recreating the view and resetting its state without re-running onAppear).
    /// Compares the untransposed source score, because the engine's displayed score changes with transpose.
    private var isScoreReady: Bool {
        if didLoad { return true }
        if let memoryScore, engine.sourceScore == memoryScore { return true }
        return false
    }

    private func loadScore() {
        guard !didLoad else { return }
        do {
            let score: Score
            if let memoryScore {
                score = memoryScore
            } else if let libraryItem {
                score = try ScoreLibrary.shared.score(for: libraryItem)
            } else {
                throw MusicXMLParseError.malformed("No score to load")
            }
            engine.load(score: score)
            applyInitialOverrides()
            loadError = nil
            didLoad = true
        } catch {
            loadError = error.localizedDescription
            print("[Sightread] ERROR load score: \(error.localizedDescription)")
        }
    }

    private func applyInitialOverrides() {
        if let tempo = initialTempo {
            engine.tempoBPM = tempo
        }
        if let transpose = initialTranspose {
            engine.transposeSemitones = transpose
        }
        if let name = initialInstrumentName,
           let match = InstrumentCatalog.all.first(where: {
               $0.displayName.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
           })
        {
            engine.instrument = match
        }
    }

    private func scheduleAutoplayIfNeeded() {
        guard autoplay, !didStartAutoplay else { return }
        didStartAutoplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            print("[Sightread] autoplay starting")
            engine.play()
        }
    }

    private func scheduleDemoIfNeeded() {
        guard demoChanges, !didScheduleDemo else { return }
        didScheduleDemo = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            engine.tempoBPM = 150
            print("[Sightread] demo change tempo=150")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
            engine.transposeSemitones = 2
            print("[Sightread] demo change transpose=+2")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
            if let violin = InstrumentCatalog.all.first(where: { $0.displayName == "Violin" }) {
                engine.instrument = violin
                print("[Sightread] demo change instrument=Violin")
            }
        }
    }
}
