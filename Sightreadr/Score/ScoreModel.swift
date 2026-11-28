import Foundation

/// Diatonic letter name (C through B).
nonisolated enum PitchStep: String, Sendable, Hashable, CaseIterable {
    case c = "C"
    case d = "D"
    case e = "E"
    case f = "F"
    case g = "G"
    case a = "A"
    case b = "B"

    /// Semitone offset from C within an octave (ignoring accidentals).
    var semitoneOffset: Int {
        switch self {
        case .c: return 0
        case .d: return 2
        case .e: return 4
        case .f: return 5
        case .g: return 7
        case .a: return 9
        case .b: return 11
        }
    }

    /// Index on the letter circle (C=0 … B=6).
    var letterIndex: Int {
        switch self {
        case .c: return 0
        case .d: return 1
        case .e: return 2
        case .f: return 3
        case .g: return 4
        case .a: return 5
        case .b: return 6
        }
    }

    static func from(letterIndex: Int) -> PitchStep {
        let steps = PitchStep.allCases
        let idx = ((letterIndex % 7) + 7) % 7
        return steps[idx]
    }
}

/// Written pitch: letter, accidental (−2…+2), and octave.
nonisolated struct Pitch: Sendable, Hashable, Equatable {
    var step: PitchStep
    /// Chromatic alteration in semitones (−2 = double-flat … +2 = double-sharp).
    var alter: Int
    var octave: Int

    init(step: PitchStep, alter: Int = 0, octave: Int) {
        self.step = step
        self.alter = max(-2, min(2, alter))
        self.octave = octave
    }

    /// MIDI note number (C4 = 60).
    var midiNumber: Int {
        (octave + 1) * 12 + step.semitoneOffset + alter
    }

    /// Display name such as `"F#4"` or `"Bb3"`.
    var displayName: String {
        let accidental: String
        switch alter {
        case -2: accidental = "bb"
        case -1: accidental = "b"
        case 0:  accidental = ""
        case 1:  accidental = "#"
        case 2:  accidental = "##"
        default: accidental = alter > 0 ? String(repeating: "#", count: alter) : String(repeating: "b", count: -alter)
        }
        return "\(step.rawValue)\(accidental)\(octave)"
    }
}

/// Note duration type as written in MusicXML.
nonisolated enum NoteType: String, Sendable, Hashable, CaseIterable {
    case whole
    case half
    case quarter
    case eighth
    case sixteenth = "16th"

    /// Duration in quarter-note beats (undotted).
    var beats: Double {
        switch self {
        case .whole: return 4
        case .half: return 2
        case .quarter: return 1
        case .eighth: return 0.5
        case .sixteenth: return 0.25
        }
    }

    /// Duration in quarter-note beats including augmentation dots.
    func durationBeats(dots: Int = 0) -> Double {
        var value = beats
        var addition = beats * 0.5
        let count = max(0, dots)
        for _ in 0..<count {
            value += addition
            addition *= 0.5
        }
        return value
    }

    /// Spoken name for accessibility, e.g. `"quarter"`.
    var accessibilityName: String {
        switch self {
        case .whole: return "whole"
        case .half: return "half"
        case .quarter: return "quarter"
        case .eighth: return "eighth"
        case .sixteenth: return "sixteenth"
        }
    }

    static func from(musicXMLType: String) -> NoteType? {
        switch musicXMLType {
        case "whole": return .whole
        case "half": return .half
        case "quarter": return .quarter
        case "eighth": return .eighth
        case "16th": return .sixteenth
        default: return nil
        }
    }
}

/// Explicit accidental chosen in the fix UI (`nil` = none / follow key signature).
nonisolated enum WrittenAccidental: Int, Sendable, Hashable, CaseIterable {
    case sharp = 1
    case natural = 0
    case flat = -1

    var alter: Int { rawValue }
}

/// Key signature (circle-of-fifths index and mode).
nonisolated struct KeySignature: Sendable, Hashable, Equatable {
    /// Circle of fifths: −7…+7 (negative = flats, positive = sharps).
    var fifths: Int
    var mode: String

    init(fifths: Int = 0, mode: String = "major") {
        self.fifths = fifths
        self.mode = mode
    }
}

/// Time signature.
nonisolated struct TimeSignature: Sendable, Hashable, Equatable {
    var beats: Int
    var beatType: Int

    init(beats: Int = 4, beatType: Int = 4) {
        self.beats = beats
        self.beatType = beatType
    }

    /// Length of one measure in quarter-note beats.
    var measureLengthBeats: Double {
        Double(beats) * (4.0 / Double(beatType))
    }
}

/// Clef for one staff.
nonisolated struct Clef: Sendable, Hashable, Equatable {
    var sign: String
    var line: Int
    /// Staff number (1-based).
    var staff: Int

    init(sign: String = "G", line: Int = 2, staff: Int = 1) {
        self.sign = sign
        self.line = line
        self.staff = staff
    }
}

/// Attributes that apply at the start of a measure (may carry over from prior measures).
nonisolated struct MeasureAttributes: Sendable, Hashable, Equatable {
    var key: KeySignature
    var time: TimeSignature
    /// Clefs keyed by staff number (1-based).
    var clefs: [Int: Clef]

    init(
        key: KeySignature = KeySignature(),
        time: TimeSignature = TimeSignature(),
        clefs: [Int: Clef] = [1: Clef()]
    ) {
        self.key = key
        self.time = time
        self.clefs = clefs
    }
}

/// One measure in the score.
nonisolated struct Measure: Sendable, Hashable, Equatable {
    /// Zero-based index in `Score.measures`.
    var index: Int
    /// MusicXML measure number (usually 1-based).
    var number: Int
    /// Absolute onset of the measure in quarter-note beats from score start.
    var startBeat: Double
    /// Length of the measure in quarter-note beats.
    var lengthBeats: Double
    var attributes: MeasureAttributes
}

/// A sounding note or rest with absolute timing.
nonisolated struct NoteEvent: Sendable, Identifiable, Hashable, Equatable {
    /// Stable integer identity (index into the parsed note stream).
    var id: Int
    /// Staff number (1 or 2).
    var staff: Int
    var voice: Int
    /// `nil` means rest.
    var pitch: Pitch?
    var type: NoteType
    var dots: Int
    var tieStart: Bool
    var tieStop: Bool
    var isChord: Bool
    /// Absolute onset in quarter-note beats from score start.
    var onsetBeats: Double
    /// Duration in quarter-note beats.
    var durationBeats: Double
    var measureIndex: Int
    /// Explicit written accidental from the fix UI; `nil` means none (key signature).
    var writtenAccidental: WrittenAccidental? = nil
}

/// A complete parsed score ready for playback and display.
nonisolated struct Score: Sendable, Hashable, Equatable {
    var title: String
    var composer: String
    var staffCount: Int
    var measures: [Measure]
    var notes: [NoteEvent]
    /// Default tempo in beats per minute.
    var tempoBPM: Double

    init(
        title: String = "",
        composer: String = "",
        staffCount: Int = 1,
        measures: [Measure] = [],
        notes: [NoteEvent] = [],
        tempoBPM: Double = 120
    ) {
        self.title = title
        self.composer = composer
        self.staffCount = staffCount
        self.measures = measures
        self.notes = notes
        self.tempoBPM = tempoBPM
    }

    /// Total length of the score in quarter-note beats.
    var totalBeats: Double {
        guard let last = measures.last else { return 0 }
        return last.startBeat + last.lengthBeats
    }
}
