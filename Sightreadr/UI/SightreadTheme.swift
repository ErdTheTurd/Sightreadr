import SwiftUI

/// Shared visual tokens: warm paper score surface, dark ink, one restrained accent.
enum SightreadTheme {
    /// Off-white paper (~#FAF7F0). Stays light in Dark Mode.
    static let paper = Color(red: 250 / 255, green: 247 / 255, blue: 240 / 255)
    /// Dark ink (~#1F1D1A).
    static let ink = Color(red: 31 / 255, green: 29 / 255, blue: 26 / 255)
    /// Deep ink blue (~#2F4A6D) — primary actions and note highlight.
    static let accent = Color(red: 47 / 255, green: 74 / 255, blue: 109 / 255)
    /// Soft accent wash behind highlighted notes.
    static let accentWash = Color(red: 47 / 255, green: 74 / 255, blue: 109 / 255).opacity(0.14)

    static let paperShadow = Color.black.opacity(0.08)

    /// Human-readable key name from circle-of-fifths index, e.g. `"D major"`.
    static func keyName(fifths: Int, mode: String = "major") -> String {
        let tonic: String
        switch fifths {
        case 0: tonic = "C"
        case 1: tonic = "G"
        case 2: tonic = "D"
        case 3: tonic = "A"
        case 4: tonic = "E"
        case 5: tonic = "B"
        case 6: tonic = "F♯"
        case -1: tonic = "F"
        case -2: tonic = "B♭"
        case -3: tonic = "E♭"
        case -4: tonic = "A♭"
        case -5: tonic = "D♭"
        case -6: tonic = "G♭"
        case 7: tonic = "C♯"
        case -7: tonic = "C♭"
        default:
            let step = Transposer.tonicStep(fifths: Transposer.wrapFifths(fifths))
            tonic = step.rawValue
        }
        let modeLabel = mode.lowercased().contains("minor") ? "minor" : "major"
        return "\(tonic) \(modeLabel)"
    }

    static func transposeLabel(semitones: Int, score: Score?) -> String {
        let sign = semitones >= 0 ? "+\(semitones)" : "\(semitones)"
        let fifths = score?.measures.first?.attributes.key.fifths ?? 0
        let mode = score?.measures.first?.attributes.key.mode ?? "major"
        return "\(sign) · \(keyName(fifths: fifths, mode: mode))"
    }
}
