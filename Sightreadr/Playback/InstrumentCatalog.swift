import Foundation

/// A General MIDI instrument available for playback.
nonisolated struct Instrument: Sendable, Hashable, Identifiable, Equatable {
    /// Stable identity (GM program number).
    var id: Int { Int(program) }
    /// Display name shown in the UI.
    var displayName: String
    /// General MIDI program number (0-based).
    var program: UInt8
    /// SoundFont resource name (no extension) used for this instrument.
    var soundFontName: String
    /// Program number passed to `loadSoundBankInstrument` (defaults to `program`).
    var soundFontProgram: UInt8

    init(
        displayName: String,
        program: UInt8,
        soundFontName: String,
        soundFontProgram: UInt8? = nil
    ) {
        self.displayName = displayName
        self.program = program
        self.soundFontName = soundFontName
        self.soundFontProgram = soundFontProgram ?? program
    }
}

/// Built-in GM instrument list for Sightread.
nonisolated enum InstrumentCatalog {
    static let all: [Instrument] = [
        Instrument(displayName: "Piano", program: 0, soundFontName: "UprightPianoKW-small"),
        Instrument(displayName: "Violin", program: 40, soundFontName: "GeneralUser-GS"),
        Instrument(displayName: "Cello", program: 42, soundFontName: "GeneralUser-GS"),
        Instrument(displayName: "Clarinet", program: 71, soundFontName: "Clarinet-20190818", soundFontProgram: 0),
        Instrument(displayName: "Flute", program: 73, soundFontName: "GeneralUser-GS"),
    ]

    static let piano = all[0]

    static func instrument(program: UInt8) -> Instrument? {
        all.first { $0.program == program }
    }
}
