import AVFoundation
import AudioToolbox
import Foundation
import Observation
import os

/// Schedules MIDI playback of a `Score` with optional count-in metronome.
@MainActor
@Observable
final class PlaybackEngine {

    // MARK: - Observable state

    /// Untransposed score as loaded.
    private(set) var sourceScore: Score?
    /// Score after transposition (what is heard / highlighted).
    private(set) var score: Score?

    var tempoBPM: Double = 120 {
        didSet {
            let clamped = min(200, max(40, tempoBPM))
            if clamped != tempoBPM {
                tempoBPM = clamped
                return
            }
            logNotice("tempo=\(Int(tempoBPM.rounded()))")
            if isPlaying || isCountingIn {
                resyncClockAnchor()
            }
        }
    }

    var transposeSemitones: Int = 0 {
        didSet {
            let clamped = min(12, max(-12, transposeSemitones))
            if clamped != transposeSemitones {
                transposeSemitones = clamped
                return
            }
            applyTranspose(logChange: true)
        }
    }

    var instrument: Instrument = InstrumentCatalog.piano {
        didSet {
            if oldValue.program != instrument.program {
                reloadInstrumentProgram()
            }
        }
    }

    private(set) var isPlaying = false
    private(set) var isCountingIn = false
    /// When true, play one bar of metronome clicks before the music.
    var countIn: Bool = true
    private(set) var currentNoteIDs: Set<Int> = []
    private(set) var positionBeats: Double = 0
    private(set) var lastError: String?

    // MARK: - Audio

    private let audioEngine = AVAudioEngine()
    private let melodicSampler = AVAudioUnitSampler()
    private let clickSampler = AVAudioUnitSampler()
    private var graphPrepared = false
    private var engineStarted = false
    private var soundFontAvailable = false

    // MARK: - Scheduler

    /// Cancelled from `deinit` (nonisolated); only touched on the main actor otherwise.
    nonisolated(unsafe) private var timer: DispatchSourceTimer?
    private var clockAnchorHostTime: UInt64 = 0
    private var clockAnchorBeats: Double = 0
    private var countInLengthBeats: Double = 0
    /// MIDI note numbers currently held on the melodic sampler, keyed by span id.
    private var soundingSpans: [Int: UInt8] = [:]
    private var firedSpanStarts: Set<Int> = []
    private var firedSpanEnds: Set<Int> = []
    private var firedClickBeats: Set<Int> = []
    private var soundSpans: [SoundSpan] = []
    private var nextSpanID = 0

    private let logger = Logger(subsystem: "com.sightread.app", category: "playback")

    // MARK: - Init

    init() {
        // Do not touch mainMixerNode / outputNode here — accessing them instantiates
        // RemoteIO and can SIGABRT if the audio server RPC times out during launch.
        locateAndLoadSoundFont()
    }

    deinit {
        timer?.cancel()
    }

    // MARK: - Public controls

    func load(score newScore: Score) {
        stop()
        sourceScore = newScore
        score = newScore
        positionBeats = 0
        currentNoteIDs = []
        let newTempo = min(200, max(40, newScore.tempoBPM))
        if tempoBPM != newTempo {
            tempoBPM = newTempo
        } else {
            logNotice("tempo=\(Int(tempoBPM.rounded()))")
        }
        if transposeSemitones != 0 {
            transposeSemitones = 0 // didSet recomputes score + spans
        } else {
            rebuildSoundSpans()
        }
        logNotice("load score=\(newScore.title) tempo=\(Int(tempoBPM.rounded())) measures=\(newScore.measures.count)")
    }

    func play() {
        guard let score else {
            lastError = "No score loaded"
            logError("play failed: no score loaded")
            return
        }
        guard soundFontAvailable else {
            lastError = lastError ?? "Soundfont missing"
            logError("play failed: soundfont not available")
            return
        }

        do {
            try activateSessionAndEngine()
        } catch {
            lastError = error.localizedDescription
            logError("audio engine start failed: \(error.localizedDescription)")
            return
        }

        // Resume from pause, or start fresh / after stop.
        if !isPlaying && !isCountingIn && positionBeats <= 0 {
            positionBeats = 0
            firedSpanStarts.removeAll()
            firedSpanEnds.removeAll()
            firedClickBeats.removeAll()
            soundingSpans.removeAll()
            if countIn {
                countInLengthBeats = score.measures.first?.lengthBeats
                    ?? score.measures.first?.attributes.time.measureLengthBeats
                    ?? 4
                isCountingIn = true
                clockAnchorBeats = -countInLengthBeats
                positionBeats = -countInLengthBeats
            } else {
                countInLengthBeats = 0
                isCountingIn = false
                clockAnchorBeats = 0
                positionBeats = 0
            }
        } else {
            // Resuming from pause: keep position.
            clockAnchorBeats = positionBeats
            isCountingIn = positionBeats < 0
        }

        clockAnchorHostTime = machAbsoluteTime()
        isPlaying = true
        startTimer()
        logNotice(
            "play score=\(score.title) tempo=\(Int(tempoBPM.rounded())) countIn=\(countIn && positionBeats < 0)"
        )
    }

    func pause() {
        guard isPlaying || isCountingIn else { return }
        silenceAllNotes()
        isPlaying = false
        // Keep isCountingIn if we paused mid-count-in so resume continues.
        stopTimer()
        logNotice("pause position=\(String(format: "%.2f", positionBeats))")
    }

    func stop() {
        silenceAllNotes()
        stopTimer()
        isPlaying = false
        isCountingIn = false
        positionBeats = 0
        currentNoteIDs = []
        firedSpanStarts.removeAll()
        firedSpanEnds.removeAll()
        firedClickBeats.removeAll()
        logNotice("stop")
    }

    /// Plays a short preview of a single pitch (used by the fix screen after edits).
    func previewPitch(_ pitch: Pitch, duration: TimeInterval = 0.32) {
        guard soundFontAvailable else { return }
        do {
            try activateSessionAndEngine()
        } catch {
            lastError = error.localizedDescription
            logError("preview failed: \(error.localizedDescription)")
            return
        }

        let midi = UInt8(clamping: pitch.midiNumber)
        melodicSampler.startNote(midi, withVelocity: 88, onChannel: 0)
        let sampler = melodicSampler
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            sampler.stopNote(midi, onChannel: 0)
        }
        logNotice("preview pitch=\(pitch.displayName) midi=\(midi)")
    }

    // MARK: - Soundfont / instrument

    private func locateAndLoadSoundFont() {
        // Synchronized resources are flattened into the bundle root.
        guard let generalUserURL = Bundle.main.url(forResource: "GeneralUser-GS", withExtension: "sf2") else {
            soundFontAvailable = false
            lastError = "Missing GeneralUser-GS.sf2 in app bundle"
            logError(lastError!)
            return
        }
        guard let melodicURL = Bundle.main.url(forResource: instrument.soundFontName, withExtension: "sf2") else {
            soundFontAvailable = false
            lastError = "Missing \(instrument.soundFontName).sf2 in app bundle"
            logError(lastError!)
            return
        }
        do {
            // SDK names: kAUSampler_DefaultMelodicBankMSB (0x79),
            // kAUSampler_DefaultPercussionBankMSB (0x78), kAUSampler_DefaultBankLSB (0).
            try melodicSampler.loadSoundBankInstrument(
                at: melodicURL,
                program: instrument.soundFontProgram,
                bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB),
                bankLSB: UInt8(kAUSampler_DefaultBankLSB)
            )
            try clickSampler.loadSoundBankInstrument(
                at: generalUserURL,
                program: 0,
                bankMSB: UInt8(kAUSampler_DefaultPercussionBankMSB),
                bankLSB: UInt8(kAUSampler_DefaultBankLSB)
            )
            soundFontAvailable = true
            lastError = nil
            logNotice(
                "instrument=\(instrument.displayName) program=\(instrument.program) soundFontProgram=\(instrument.soundFontProgram) sf2=\(instrument.soundFontName) loaded=true"
            )
            logMelodicPreset()
        } catch {
            soundFontAvailable = false
            lastError = "Failed to load soundfont: \(error.localizedDescription)"
            logError(lastError!)
        }
    }

    private func reloadInstrumentProgram() {
        silenceAllNotes()
        guard soundFontAvailable else {
            locateAndLoadSoundFont()
            return
        }
        guard let url = Bundle.main.url(forResource: instrument.soundFontName, withExtension: "sf2") else {
            lastError = "Missing \(instrument.soundFontName).sf2 in app bundle"
            logError(lastError!)
            logNotice(
                "instrument=\(instrument.displayName) program=\(instrument.program) soundFontProgram=\(instrument.soundFontProgram) sf2=\(instrument.soundFontName) loaded=false"
            )
            return
        }
        do {
            try melodicSampler.loadSoundBankInstrument(
                at: url,
                program: instrument.soundFontProgram,
                bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB),
                bankLSB: UInt8(kAUSampler_DefaultBankLSB)
            )
            logNotice(
                "instrument=\(instrument.displayName) program=\(instrument.program) soundFontProgram=\(instrument.soundFontProgram) sf2=\(instrument.soundFontName) loaded=true"
            )
            logMelodicPreset()
            // Re-strike notes that should still be held at the current position.
            if isPlaying {
                let pos = positionBeats
                for span in soundSpans where span.startBeat <= pos && pos < span.endBeat {
                    melodicSampler.startNote(span.midi, withVelocity: 96, onChannel: 0)
                    soundingSpans[span.id] = span.midi
                    firedSpanStarts.insert(span.id)
                }
            }
        } catch {
            lastError = "Failed to load instrument: \(error.localizedDescription)"
            logError(lastError!)
            logNotice(
                "instrument=\(instrument.displayName) program=\(instrument.program) soundFontProgram=\(instrument.soundFontProgram) sf2=\(instrument.soundFontName) loaded=false"
            )
        }
    }

    /// Attaches samplers and connects them to the mixer. Touching `mainMixerNode`
    /// spins up RemoteIO, so this must not run until audio is actually needed.
    private func prepareAudioGraphIfNeeded() {
        guard !graphPrepared else { return }
        audioEngine.attach(melodicSampler)
        audioEngine.attach(clickSampler)
        audioEngine.connect(melodicSampler, to: audioEngine.mainMixerNode, format: nil)
        audioEngine.connect(clickSampler, to: audioEngine.mainMixerNode, format: nil)
        graphPrepared = true
    }

    private func activateSessionAndEngine() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback)
        try session.setActive(true)
        prepareAudioGraphIfNeeded()
        if !engineStarted {
            try audioEngine.start()
            engineStarted = true
        } else if !audioEngine.isRunning {
            try audioEngine.start()
        }
    }

    // MARK: - Transpose

    private func applyTranspose(logChange: Bool) {
        guard let source = sourceScore else { return }
        let oldScore = score
        let newScore = Transposer.transpose(source, semitones: transposeSemitones)
        score = newScore
        rebuildSoundSpans()

        // If notes are currently sounding, restart them at the new pitch.
        if isPlaying {
            silenceAllNotes()
            firedSpanStarts.removeAll()
            firedSpanEnds.removeAll()
            // Spans whose start has already passed will be re-triggered below on next tick
            // only if we clear fired flags for active ones — re-fire active spans now.
            let pos = positionBeats
            for span in soundSpans where span.startBeat <= pos && pos < span.endBeat {
                melodicSampler.startNote(span.midi, withVelocity: 96, onChannel: 0)
                soundingSpans[span.id] = span.midi
                firedSpanStarts.insert(span.id)
            }
        }

        if logChange {
            let sign = transposeSemitones >= 0 ? "+\(transposeSemitones)" : "\(transposeSemitones)"
            let oldFifths = oldScore?.measures.first?.attributes.key.fifths ?? 0
            let newFifths = newScore.measures.first?.attributes.key.fifths ?? 0
            let oldFirst = oldScore?.notes.first(where: { $0.pitch != nil })?.pitch?.displayName ?? "-"
            let newFirst = newScore.notes.first(where: { $0.pitch != nil })?.pitch?.displayName ?? "-"
            logNotice(
                "transpose=\(sign) key fifths \(oldFifths)->\(newFifths) firstNote \(oldFirst)->\(newFirst)"
            )
        }
    }

    // MARK: - Sound spans (ties)

    private struct SoundSpan {
        let id: Int
        let midi: UInt8
        let startBeat: Double
        let endBeat: Double
        /// Note IDs covered by this span (attack + tied continuations) for reference.
        let noteIDs: [Int]
    }

    private func rebuildSoundSpans() {
        soundSpans = []
        nextSpanID = 0
        guard let score else { return }

        let notes = score.notes
        var consumed: Set<Int> = []

        for note in notes {
            guard let pitch = note.pitch else { continue }
            if note.tieStop { continue }
            if consumed.contains(note.id) { continue }

            var end = note.onsetBeats + note.durationBeats
            var ids = [note.id]
            consumed.insert(note.id)

            if note.tieStart {
                var expectOnset = end
                for other in notes where other.id > note.id {
                    guard let otherPitch = other.pitch else { continue }
                    guard other.staff == note.staff, other.voice == note.voice else { continue }
                    guard otherPitch.midiNumber == pitch.midiNumber else { continue }
                    guard abs(other.onsetBeats - expectOnset) < 0.0001 else { continue }
                    guard other.tieStop || other.tieStart else { continue }

                    end = other.onsetBeats + other.durationBeats
                    ids.append(other.id)
                    consumed.insert(other.id)
                    expectOnset = end
                    if other.tieStop && !other.tieStart { break }
                }
            }

            let midi = UInt8(clamping: pitch.midiNumber)
            let span = SoundSpan(id: nextSpanID, midi: midi, startBeat: note.onsetBeats, endBeat: end, noteIDs: ids)
            nextSpanID += 1
            soundSpans.append(span)
        }
    }

    // MARK: - Timer / clock

    private func startTimer() {
        stopTimer()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in
            self?.tick()
        }
        t.resume()
        timer = t
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func resyncClockAnchor() {
        clockAnchorHostTime = machAbsoluteTime()
        clockAnchorBeats = positionBeats
    }

    private func machAbsoluteTime() -> UInt64 {
        mach_absolute_time()
    }

    private func hostTimeSeconds(since start: UInt64) -> Double {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let elapsed = mach_absolute_time() - start
        let nanos = Double(elapsed) * Double(info.numer) / Double(info.denom)
        return nanos / 1_000_000_000.0
    }

    private func tick() {
        guard isPlaying || isCountingIn else { return }
        let elapsed = hostTimeSeconds(since: clockAnchorHostTime)
        let beatsPerSecond = tempoBPM / 60.0
        let newPos = clockAnchorBeats + elapsed * beatsPerSecond
        positionBeats = newPos

        if newPos < 0 {
            isCountingIn = true
            handleCountInClicks(at: newPos)
            updateHighlights(at: newPos)
            return
        }

        if isCountingIn {
            isCountingIn = false
            logNotice("count-in finished")
        }

        handleMelodicSpans(at: newPos)
        updateHighlights(at: newPos)

        if let score, newPos >= score.totalBeats {
            logNotice("end of score")
            stop()
        }
    }

    // MARK: - Count-in clicks

    private func handleCountInClicks(at position: Double) {
        guard let score, countInLengthBeats > 0 else { return }
        let time = score.measures.first?.attributes.time ?? TimeSignature()
        let beatLength = 4.0 / Double(time.beatType) // length of one written beat in quarter-note beats
        let beatsInBar = time.beats

        // Position within the count-in bar: 0..<countInLengthBeats
        let local = position + countInLengthBeats
        guard local >= 0 else { return }

        let beatIndex = Int(floor(local / beatLength))
        guard beatIndex >= 0, beatIndex < beatsInBar else { return }
        guard !firedClickBeats.contains(beatIndex) else { return }

        // Only fire when we've actually reached this beat.
        let beatStart = Double(beatIndex) * beatLength
        guard local >= beatStart else { return }

        firedClickBeats.insert(beatIndex)
        let isAccent = (beatIndex == 0)
        let note: UInt8 = isAccent ? 76 : 77
        clickSampler.startNote(note, withVelocity: isAccent ? 110 : 90, onChannel: 0)
        // Short click — stop shortly via delayed stop (approx 50ms).
        let sampler = clickSampler
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            sampler.stopNote(note, onChannel: 0)
        }
        logNotice("click beat=\(beatIndex + 1)")
    }

    // MARK: - Melodic scheduling

    private func handleMelodicSpans(at position: Double) {
        for span in soundSpans {
            if position >= span.startBeat && !firedSpanStarts.contains(span.id) {
                firedSpanStarts.insert(span.id)
                melodicSampler.startNote(span.midi, withVelocity: 96, onChannel: 0)
                soundingSpans[span.id] = span.midi
            }
            if position >= span.endBeat && !firedSpanEnds.contains(span.id) {
                firedSpanEnds.insert(span.id)
                if let midi = soundingSpans.removeValue(forKey: span.id) {
                    melodicSampler.stopNote(midi, onChannel: 0)
                }
            }
        }
    }

    private func updateHighlights(at position: Double) {
        guard let score else {
            setHighlights([])
            return
        }
        if position < 0 {
            setHighlights([])
            return
        }
        var ids = Set<Int>()
        for note in score.notes {
            guard note.pitch != nil else { continue }
            let start = note.onsetBeats
            let end = note.onsetBeats + note.durationBeats
            if position >= start && position < end {
                ids.insert(note.id)
            }
        }
        setHighlights(ids)
    }

    private func setHighlights(_ ids: Set<Int>) {
        guard ids != currentNoteIDs else { return }
        currentNoteIDs = ids
        let pitches: [String]
        if let score {
            pitches = ids.sorted().compactMap { id in
                score.notes.first(where: { $0.id == id })?.pitch?.displayName
            }
        } else {
            pitches = []
        }
        let idList = ids.sorted().map(String.init).joined(separator: ", ")
        let pitchList = pitches.joined(separator: ", ")
        logNotice(
            "highlight ids=[\(idList)] pitches=[\(pitchList)] beat=\(String(format: "%.2f", positionBeats))"
        )
    }

    private func silenceAllNotes() {
        for (_, midi) in soundingSpans {
            melodicSampler.stopNote(midi, onChannel: 0)
        }
        soundingSpans.removeAll()
        // Also all-notes-off style safety:
        for n in 0...127 {
            melodicSampler.stopNote(UInt8(n), onChannel: 0)
        }
    }

    // MARK: - Logging

    private func logMelodicPreset() {
        let au = melodicSampler.auAudioUnit
        let preset = au.currentPreset
        let name = preset?.name ?? "n/a"
        let number = preset.map { String($0.number) } ?? "n/a"
        logNotice(
            "preset loaded: name=\(name) number=\(number) program=\(instrument.program) soundFontProgram=\(instrument.soundFontProgram) bankMSB=121 bankLSB=0 sf2=\(instrument.soundFontName).sf2"
        )
        if let factory = au.factoryPresets {
            let listed = factory.map { "\($0.number):\($0.name)" }.joined(separator: ", ")
            logNotice("factoryPresets=[\(listed)] currentPreset=\(name)#\(number)")
        } else {
            logNotice("factoryPresets=nil currentPreset=\(name)#\(number)")
        }
    }

    private func logNotice(_ message: String) {
        logger.notice("\(message, privacy: .public)")
        print("[Sightread] \(message)")
    }

    private func logError(_ message: String) {
        logger.error("\(message, privacy: .public)")
        print("[Sightread] ERROR \(message)")
    }
}
