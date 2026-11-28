import Foundation

/// Pure transposition of a `Score` by a fixed number of semitones, with
/// correct key-signature and note respelling on the circle of fifths.
nonisolated enum Transposer {

    /// Returns a new score transposed by `semitones` (positive = up).
    static func transpose(_ score: Score, semitones: Int) -> Score {
        guard semitones != 0 else { return score }

        let fifthsDelta = fifthsShift(forSemitones: semitones)

        var newMeasures = score.measures
        for i in newMeasures.indices {
            let oldFifths = newMeasures[i].attributes.key.fifths
            let newFifths = wrapFifths(oldFifths + fifthsDelta)
            newMeasures[i].attributes.key.fifths = newFifths
        }

        // Letter shift from the score's initial key (or C if none).
        let oldFifths = score.measures.first?.attributes.key.fifths ?? 0
        let newFifths = wrapFifths(oldFifths + fifthsDelta)
        let letterShift = diatonicLetterShift(fromFifths: oldFifths, toFifths: newFifths)

        let newNotes: [NoteEvent] = score.notes.map { note in
            guard let pitch = note.pitch else { return note }
            var copy = note
            copy.pitch = transposePitch(pitch, semitones: semitones, letterShift: letterShift)
            return copy
        }

        return Score(
            title: score.title,
            composer: score.composer,
            staffCount: score.staffCount,
            measures: newMeasures,
            notes: newNotes,
            tempoBPM: score.tempoBPM
        )
    }

    // MARK: - Circle of fifths

    /// Map semitone interval → fifths steps: `(semitones * 7) mod 12` into −6…+6
    /// (preferring −6 over +6 for the tritone / Gb).
    static func fifthsShift(forSemitones semitones: Int) -> Int {
        var n = ((semitones % 12) + 12) % 12
        n = (n * 7) % 12
        if n > 6 {
            n -= 12
        }
        // ±6 → prefer −6 (G♭)
        if n == 6 {
            n = -6
        }
        return n
    }

    /// Clamp / wrap fifths into a reasonable written range (−7…+7 preferred via −6…+6).
    static func wrapFifths(_ fifths: Int) -> Int {
        var f = fifths
        while f > 6 { f -= 12 }
        while f < -6 { f += 12 }
        if f == 6 { f = -6 }
        return f
    }

    /// Tonic letter for a major key given its fifths index.
    static func tonicStep(fifths: Int) -> PitchStep {
        // C=0, G=1, D=2, A=3, E=4, B=5, F♯=6/−6, D♭=−5, A♭=−4, E♭=−3, B♭=−2, F=−1
        if fifths >= 0 {
            let map: [PitchStep] = [.c, .g, .d, .a, .e, .b, .f]
            return map[fifths % 7]
        } else {
            let map: [PitchStep] = [.c, .f, .b, .e, .a, .d, .g]
            return map[((-fifths) % 7)]
        }
    }

    /// Diatonic letter distance from old tonic to new tonic (−3…+3 typically).
    static func diatonicLetterShift(fromFifths old: Int, toFifths new: Int) -> Int {
        let oldLetter = tonicStep(fifths: old).letterIndex
        let newLetter = tonicStep(fifths: new).letterIndex
        var shift = newLetter - oldLetter
        // Normalize to −3…+3 so we prefer the shorter spelling direction.
        if shift > 3 { shift -= 7 }
        if shift < -3 { shift += 7 }
        return shift
    }

    // MARK: - Pitch respelling

    /// Transpose one pitch: shift the letter by `letterShift`, then choose the
    /// accidental (−2…+2) that yields `oldMIDI + semitones`, adjusting octave
    /// when crossing the B/C boundary.
    static func transposePitch(_ pitch: Pitch, semitones: Int, letterShift: Int) -> Pitch {
        let targetMIDI = pitch.midiNumber + semitones

        var newLetterIndex = pitch.step.letterIndex + letterShift
        var octave = pitch.octave

        // Crossing B↔C changes octave.
        while newLetterIndex > 6 {
            newLetterIndex -= 7
            octave += 1
        }
        while newLetterIndex < 0 {
            newLetterIndex += 7
            octave -= 1
        }

        let newStep = PitchStep.from(letterIndex: newLetterIndex)

        // Natural MIDI of the new letter at this octave, then alter to match target.
        let naturalMIDI = (octave + 1) * 12 + newStep.semitoneOffset
        var alter = targetMIDI - naturalMIDI

        // If alter is outside −2…+2, nudge the octave (rare with sensible letter shifts).
        if alter > 2 {
            octave += 1
            alter = targetMIDI - ((octave + 1) * 12 + newStep.semitoneOffset)
        } else if alter < -2 {
            octave -= 1
            alter = targetMIDI - ((octave + 1) * 12 + newStep.semitoneOffset)
        }

        alter = max(-2, min(2, alter))
        return Pitch(step: newStep, alter: alter, octave: octave)
    }
}
