import Foundation

/// SMuFL codepoints used by the score engraver (Bravura).
enum SMuFL {
    // Clefs
    static let gClef = Character(UnicodeScalar(0xE050)!)
    static let fClef = Character(UnicodeScalar(0xE062)!)

    // Noteheads
    static let noteheadWhole = Character(UnicodeScalar(0xE0A2)!)
    static let noteheadHalf = Character(UnicodeScalar(0xE0A3)!)
    static let noteheadBlack = Character(UnicodeScalar(0xE0A4)!)

    // Accidentals
    static let accidentalFlat = Character(UnicodeScalar(0xE260)!)
    static let accidentalNatural = Character(UnicodeScalar(0xE261)!)
    static let accidentalSharp = Character(UnicodeScalar(0xE262)!)
    static let accidentalDoubleSharp = Character(UnicodeScalar(0xE263)!)
    static let accidentalDoubleFlat = Character(UnicodeScalar(0xE264)!)

    // Time signature digits E080–E089
    static let timeSig0 = Character(UnicodeScalar(0xE080)!)
    static let timeSig1 = Character(UnicodeScalar(0xE081)!)
    static let timeSig2 = Character(UnicodeScalar(0xE082)!)
    static let timeSig3 = Character(UnicodeScalar(0xE083)!)
    static let timeSig4 = Character(UnicodeScalar(0xE084)!)
    static let timeSig5 = Character(UnicodeScalar(0xE085)!)
    static let timeSig6 = Character(UnicodeScalar(0xE086)!)
    static let timeSig7 = Character(UnicodeScalar(0xE087)!)
    static let timeSig8 = Character(UnicodeScalar(0xE088)!)
    static let timeSig9 = Character(UnicodeScalar(0xE089)!)

    // Rests
    static let restWhole = Character(UnicodeScalar(0xE4E3)!)
    static let restHalf = Character(UnicodeScalar(0xE4E4)!)
    static let restQuarter = Character(UnicodeScalar(0xE4E5)!)
    static let rest8th = Character(UnicodeScalar(0xE4E6)!)
    static let rest16th = Character(UnicodeScalar(0xE4E7)!)

    // Flags
    static let flag8thUp = Character(UnicodeScalar(0xE240)!)
    static let flag8thDown = Character(UnicodeScalar(0xE241)!)
    static let flag16thUp = Character(UnicodeScalar(0xE242)!)
    static let flag16thDown = Character(UnicodeScalar(0xE243)!)

    // Dot
    static let augmentationDot = Character(UnicodeScalar(0xE1E7)!)

    // Complete notes (stemmed) for compact UI labels
    static let noteWhole = Character(UnicodeScalar(0xE1D2)!)
    static let noteHalfUp = Character(UnicodeScalar(0xE1D3)!)
    static let noteQuarterUp = Character(UnicodeScalar(0xE1D5)!)
    static let note8thUp = Character(UnicodeScalar(0xE1D7)!)
    static let note16thUp = Character(UnicodeScalar(0xE1D9)!)

    static func timeSigDigit(_ digit: Int) -> Character {
        let clamped = max(0, min(9, digit))
        return Character(UnicodeScalar(0xE080 + clamped)!)
    }

    static func accidental(alter: Int) -> Character? {
        switch alter {
        case -2: return accidentalDoubleFlat
        case -1: return accidentalFlat
        case 0: return accidentalNatural
        case 1: return accidentalSharp
        case 2: return accidentalDoubleSharp
        default: return nil
        }
    }

    static func notehead(for type: NoteType) -> Character {
        switch type {
        case .whole: return noteheadWhole
        case .half: return noteheadHalf
        case .quarter, .eighth, .sixteenth: return noteheadBlack
        }
    }

    static func rest(for type: NoteType) -> Character {
        switch type {
        case .whole: return restWhole
        case .half: return restHalf
        case .quarter: return restQuarter
        case .eighth: return rest8th
        case .sixteenth: return rest16th
        }
    }

    /// Stemmed note glyph for duration picker labels.
    static func durationNote(for type: NoteType) -> Character {
        switch type {
        case .whole: return noteWhole
        case .half: return noteHalfUp
        case .quarter: return noteQuarterUp
        case .eighth: return note8thUp
        case .sixteenth: return note16thUp
        }
    }
}
