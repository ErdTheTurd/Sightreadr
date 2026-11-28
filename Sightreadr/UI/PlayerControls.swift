import SwiftUI

/// Transport, tempo, transpose, instrument, and count-in controls for `PlaybackEngine`.
struct PlayerControls: View {
    @Bindable var engine: PlaybackEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            transportRow
            tempoSection
            transposeSection
            instrumentSection
            countInToggle
            statusLine
        }
        .padding(16)
    }

    // MARK: - Sections

    private var transportRow: some View {
        HStack(spacing: 20) {
            Button {
                if engine.isPlaying || engine.isCountingIn {
                    engine.pause()
                } else {
                    engine.play()
                }
            } label: {
                Image(systemName: (engine.isPlaying || engine.isCountingIn) ? "pause.fill" : "play.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(SightreadTheme.accent)
            .accessibilityLabel((engine.isPlaying || engine.isCountingIn) ? "Pause" : "Play")

            Button {
                engine.stop()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 40, height: 40)
            }
            .buttonStyle(.bordered)
            .tint(SightreadTheme.accent)
            .accessibilityLabel("Stop")

            Spacer(minLength: 0)
        }
    }

    private var tempoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tempo")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text("\(Int(engine.tempoBPM.rounded())) BPM")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: $engine.tempoBPM,
                in: 40...200,
                step: 1
            )
            .tint(SightreadTheme.accent)
        }
    }

    private var transposeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Transpose")
                .font(.subheadline.weight(.medium))
            Stepper(value: $engine.transposeSemitones, in: -12...12) {
                Text(SightreadTheme.transposeLabel(semitones: engine.transposeSemitones, score: engine.score))
                    .font(.body)
                    .foregroundStyle(.primary)
            }
        }
    }

    private var instrumentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Instrument")
                .font(.subheadline.weight(.medium))
            Picker("Instrument", selection: Binding(
                get: { engine.instrument },
                set: { engine.instrument = $0 }
            )) {
                ForEach(InstrumentCatalog.all) { instrument in
                    Text(instrument.displayName).tag(instrument)
                }
            }
            .pickerStyle(.menu)
            .tint(SightreadTheme.accent)
            .id(engine.instrument.id)
        }
    }

    private var countInToggle: some View {
        Toggle(isOn: $engine.countIn) {
            Text("Count-in")
                .font(.subheadline.weight(.medium))
        }
        .tint(SightreadTheme.accent)
    }

    private var statusLine: some View {
        Text(statusText)
            .font(.footnote)
            .foregroundStyle(engine.lastError == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(statusText)
    }

    private var statusText: String {
        if let error = engine.lastError, !error.isEmpty {
            return error
        }
        if engine.isCountingIn {
            return "Counting in…"
        }
        if let score = engine.score, engine.positionBeats >= 0 {
            let bar = currentBarNumber(score: score, position: engine.positionBeats)
            if engine.isPlaying {
                return "Bar \(bar)"
            }
            if engine.positionBeats > 0 {
                return "Paused · Bar \(bar)"
            }
        }
        if engine.score == nil {
            return "No score loaded"
        }
        return "Ready"
    }

    private func currentBarNumber(score: Score, position: Double) -> Int {
        for measure in score.measures {
            let end = measure.startBeat + measure.lengthBeats
            if position >= measure.startBeat && position < end {
                return measure.number
            }
        }
        return score.measures.last?.number ?? 1
    }
}
