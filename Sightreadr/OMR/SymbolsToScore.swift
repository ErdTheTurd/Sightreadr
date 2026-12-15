import Foundation

/// Flat recognized note/rest event from `tokens2events.py`.
nonisolated struct OMRNoteEvent: Sendable, Hashable {
    var onsetQuarters: Double
    var staff: Int
    /// `nil` for rests.
    var midi: Int?
    var durationQuarters: Double
    var name: String
}

/// Port of `tokens2events.py`, plus Score construction for ScoreView / PlaybackEngine.
nonisolated enum SymbolsToScore {

    private static let stepSemitone: [Character: Int] = [
        "C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11,
    ]
    private static let sharps: [Character] = ["F", "C", "G", "D", "A", "E", "B"]
    private static let flats: [Character] = ["B", "E", "A", "D", "G", "C", "F"]
    private static let liftAlter: [String: Int] = [
        "#": 1, "##": 2, "b": -1, "bb": -2, "N": 0,
    ]

    /// One system of recognized symbols (as produced by lite2 / StaffReader).
    nonisolated struct SystemSymbols: Sendable {
        var staffCount: Int
        var symbols: [OMRSymbol]
    }

    // MARK: - dur (tokens2events.py)

    /// `dur(r)` — quarters for `note_N` / `rest_N` with optional dots (`re.match`, not full-string).
    static func durationQuarters(of rhythm: String) -> Double? {
        guard rhythm.hasPrefix("note_") || rhythm.hasPrefix("rest_") else { return nil }
        let after = rhythm.dropFirst(5)
        var i = after.startIndex
        var digits = ""
        while i < after.endIndex, after[i].isNumber {
            digits.append(after[i])
            i = after.index(after: i)
        }
        guard let denom = Int(digits), denom > 0 else { return nil }
        var dots = 0
        while i < after.endIndex, after[i] == "." {
            dots += 1
            i = after.index(after: i)
        }
        var base = 4.0 / Double(denom)
        var d = base
        var add = base
        for _ in 0..<dots {
            add /= 2
            d += add
        }
        return d
    }

    // MARK: - events (tokens2events.py)

    /// `events(systems)` — onset, staff, midi, dur, name.
    static func events(from systems: [SystemSymbols]) -> [OMRNoteEvent] {
        var ev: [OMRNoteEvent] = []
        var t = 0.0
        var key = 0

        for sysm in systems {
            var acc: [AccidentalKey: Int] = [:]
            var groups: [Group] = []
            var inChord = false

            for s in sysm.symbols {
                let r = s.rhythm
                if r.hasPrefix("keySignature_") {
                    key = Int(r.dropFirst("keySignature_".count)) ?? key
                    continue
                }
                if r == "barline" {
                    groups.append(.bar)
                    continue
                }
                if r == "chord" {
                    inChord = true
                    continue
                }
                if r.hasPrefix("note") || r.hasPrefix("rest") {
                    if inChord, case .notes = groups.last {
                        if case .notes(var list) = groups[groups.count - 1] {
                            list.append(s)
                            groups[groups.count - 1] = .notes(list)
                        }
                    } else {
                        groups.append(.notes([s]))
                    }
                    inChord = false
                }
            }

            for g in groups {
                switch g {
                case .bar:
                    acc = [:]
                case .notes(let list):
                    var stepDs: [Double] = []
                    for s in list {
                        guard let d = durationQuarters(of: s.rhythm) else { continue }
                        let staff = staffNumber(for: s.position)
                        stepDs.append(d)
                        if s.rhythm.hasPrefix("rest") {
                            ev.append(
                                OMRNoteEvent(
                                    onsetQuarters: t,
                                    staff: staff,
                                    midi: nil,
                                    durationQuarters: d,
                                    name: "rest"
                                )
                            )
                            continue
                        }
                        guard let resolved = resolvePitch(s, staff: staff, key: key, acc: &acc) else {
                            continue
                        }
                        ev.append(
                            OMRNoteEvent(
                                onsetQuarters: t,
                                staff: staff,
                                midi: resolved.midi,
                                durationQuarters: d,
                                name: resolved.name
                            )
                        )
                    }
                    if let advance = stepDs.min() {
                        t += advance
                    }
                }
            }
        }
        return ev
    }

    // MARK: - Score

    /// Build a `Score` from concatenated page systems (same structure as MusicXMLParser).
    static func score(
        from systems: [SystemSymbols],
        title: String = "OMR",
        tempoBPM: Double = 120
    ) -> Score {
        let omrEvents = events(from: systems)
        let meta = collectMeta(systems: systems)

        var staffCount = max(1, systems.map(\.staffCount).max() ?? 1)
        for e in omrEvents {
            staffCount = max(staffCount, e.staff)
        }

        var clefs = meta.clefs
        if clefs[1] == nil {
            clefs[1] = Clef(sign: "G", line: 2, staff: 1)
        }
        if staffCount > 1, clefs[2] == nil {
            clefs[2] = Clef(sign: "F", line: 4, staff: 2)
        }

        // Measure boundaries from barline times (and final cursor).
        var boundaries = meta.barTimes
        let endT = omrEvents.map { $0.onsetQuarters + $0.durationQuarters }.max() ?? 0
        if boundaries.isEmpty || (boundaries.last ?? 0) < endT - 1e-9 {
            boundaries.append(endT)
        }
        // Ensure we start from 0.
        if boundaries.first != 0 {
            // barTimes are ends of measures; prepend is implicit start at 0.
        }

        var time = TimeSignature(beats: 4, beatType: meta.beatType ?? 4)
        if let firstEnd = boundaries.first, firstEnd > 0 {
            let beats = max(1, Int((firstEnd * Double(time.beatType) / 4.0).rounded()))
            time = TimeSignature(beats: beats, beatType: time.beatType)
        }

        var measures: [Measure] = []
        var start = 0.0
        for (i, end) in boundaries.enumerated() {
            let length = max(0, end - start)
            if length <= 1e-12 && omrEvents.isEmpty { continue }
            let lengthBeats = length > 1e-12 ? length : time.measureLengthBeats
            measures.append(
                Measure(
                    index: i,
                    number: i + 1,
                    startBeat: start,
                    lengthBeats: lengthBeats,
                    attributes: MeasureAttributes(
                        key: KeySignature(fifths: meta.keyFifths, mode: "major"),
                        time: time,
                        clefs: clefs
                    )
                )
            )
            start = end
        }
        if measures.isEmpty {
            measures = [
                Measure(
                    index: 0,
                    number: 1,
                    startBeat: 0,
                    lengthBeats: time.measureLengthBeats,
                    attributes: MeasureAttributes(
                        key: KeySignature(fifths: meta.keyFifths, mode: "major"),
                        time: time,
                        clefs: clefs
                    )
                ),
            ]
        }

        // Parallel symbol stream for note type / dots / isChord (same grouping as events).
        let typed = typedNotes(from: systems)

        var notes: [NoteEvent] = []
        for (idx, e) in omrEvents.enumerated() {
            let measureIndex = measures.lastIndex(where: { e.onsetQuarters >= $0.startBeat - 1e-9 }) ?? 0
            let typeInfo = idx < typed.count ? typed[idx] : (NoteType.quarter, 0, false)
            let pitch: Pitch?
            if let midi = e.midi {
                pitch = pitchFromMIDIName(midi: midi, name: e.name)
            } else {
                pitch = nil
            }
            notes.append(
                NoteEvent(
                    id: idx,
                    staff: e.staff,
                    voice: e.staff,
                    pitch: pitch,
                    type: typeInfo.0,
                    dots: typeInfo.1,
                    tieStart: false,
                    tieStop: false,
                    isChord: typeInfo.2,
                    onsetBeats: e.onsetQuarters,
                    durationBeats: e.durationQuarters,
                    measureIndex: measureIndex
                )
            )
        }

        return Score(
            title: title,
            composer: "",
            staffCount: staffCount,
            measures: measures,
            notes: notes,
            tempoBPM: tempoBPM
        )
    }

    // MARK: - Private

    private enum Group {
        case bar
        case notes([OMRSymbol])
    }

    private struct AccidentalKey: Hashable {
        var staff: Int
        var pitchToken: String
    }

    private struct ResolvedPitch {
        var midi: Int
        var alter: Int
        var name: String
    }

    private struct ScoreMeta {
        var keyFifths: Int
        var beatType: Int?
        var clefs: [Int: Clef]
        /// Absolute times of each `barline` (measure ends), matching events() timeline.
        var barTimes: [Double]
    }

    /// Walk like events() to collect clef/key/time and barline times; ignore double bars for timing.
    private static func collectMeta(systems: [SystemSymbols]) -> ScoreMeta {
        var key = 0
        var beatType: Int?
        var clefs: [Int: Clef] = [:]
        var barTimes: [Double] = []
        var t = 0.0

        for sysm in systems {
            var groups: [Group] = []
            var inChord = false
            for s in sysm.symbols {
                let r = s.rhythm
                if r.hasPrefix("clef_"), let clef = parseClef(r, position: s.position) {
                    clefs[clef.staff] = clef
                }
                if r.hasPrefix("keySignature_") {
                    key = Int(r.dropFirst("keySignature_".count)) ?? key
                    continue
                }
                if r.hasPrefix("timeSignature/") {
                    beatType = Int(r.dropFirst("timeSignature/".count)) ?? 4
                    continue
                }
                if r == "barline" {
                    groups.append(.bar)
                    continue
                }
                if r == "chord" {
                    inChord = true
                    continue
                }
                if r.hasPrefix("note") || r.hasPrefix("rest") {
                    if inChord, case .notes = groups.last {
                        if case .notes(var list) = groups[groups.count - 1] {
                            list.append(s)
                            groups[groups.count - 1] = .notes(list)
                        }
                    } else {
                        groups.append(.notes([s]))
                    }
                    inChord = false
                }
            }
            for g in groups {
                switch g {
                case .bar:
                    barTimes.append(t)
                case .notes(let list):
                    var stepDs: [Double] = []
                    for s in list {
                        if let d = durationQuarters(of: s.rhythm) {
                            stepDs.append(d)
                        }
                    }
                    if let advance = stepDs.min() {
                        t += advance
                    }
                }
            }
        }
        return ScoreMeta(keyFifths: key, beatType: beatType, clefs: clefs, barTimes: barTimes)
    }

    /// Same grouping as events(); returns (type, dots, isChord) per emitted event.
    /// OMR `"chord"` can join simultaneous notes across staves; Score `isChord` is same-staff only.
    private static func typedNotes(from systems: [SystemSymbols]) -> [(NoteType, Int, Bool)] {
        var out: [(NoteType, Int, Bool)] = []
        for sysm in systems {
            var groups: [Group] = []
            var inChord = false
            for s in sysm.symbols {
                let r = s.rhythm
                if r.hasPrefix("keySignature_") { continue }
                if r == "barline" {
                    groups.append(.bar)
                    continue
                }
                if r == "chord" {
                    inChord = true
                    continue
                }
                if r.hasPrefix("note") || r.hasPrefix("rest") {
                    if inChord, case .notes = groups.last {
                        if case .notes(var list) = groups[groups.count - 1] {
                            list.append(s)
                            groups[groups.count - 1] = .notes(list)
                        }
                    } else {
                        groups.append(.notes([s]))
                    }
                    inChord = false
                }
            }
            for g in groups {
                guard case .notes(let list) = g else { continue }
                var seenStaff = Set<Int>()
                for s in list {
                    guard durationQuarters(of: s.rhythm) != nil else { continue }
                    let (type, dots) = noteTypeAndDots(rhythm: s.rhythm)
                    let staff = staffNumber(for: s.position)
                    // First event on this staff at the shared onset is primary; rest are chords.
                    let isChord = seenStaff.contains(staff)
                    seenStaff.insert(staff)
                    out.append((type, dots, isChord))
                }
            }
        }
        return out
    }

    private static func staffNumber(for position: String) -> Int {
        position == "lower" ? 2 : 1
    }

    private static func resolvePitch(
        _ s: OMRSymbol,
        staff: Int,
        key: Int,
        acc: inout [AccidentalKey: Int]
    ) -> ResolvedPitch? {
        let p = s.pitch
        guard let letter = p.first,
              let octv = Int(p.dropFirst()),
              let natural = stepSemitone[letter]
        else { return nil }
        let lift = s.lift
        let k = AccidentalKey(staff: staff, pitchToken: p)
        let alter: Int
        if let a = liftAlter[lift] {
            alter = a
            acc[k] = alter
        } else if let a = acc[k] {
            alter = a
        } else if key > 0, sharps.prefix(key).contains(letter) {
            alter = 1
        } else if key < 0, flats.prefix(-key).contains(letter) {
            alter = -1
        } else {
            alter = 0
        }
        let midi = 12 * (octv + 1) + natural + alter
        let altName: String
        switch alter {
        case 1: altName = "#"
        case 2: altName = "##"
        case -1: altName = "-"
        case -2: altName = "--"
        default: altName = ""
        }
        return ResolvedPitch(midi: midi, alter: alter, name: "\(letter)\(altName)\(octv)")
    }

    private static func parseClef(_ rhythm: String, position: String) -> Clef? {
        let body = rhythm.dropFirst(5)
        guard let signChar = body.first else { return nil }
        let sign = String(signChar)
        let line = Int(body.dropFirst()) ?? (sign == "F" ? 4 : 2)
        let staff = (position == "lower" || position == "lower2") ? 2 : 1
        return Clef(sign: sign, line: line, staff: staff)
    }

    private static func noteTypeAndDots(rhythm: String) -> (NoteType, Int) {
        guard rhythm.hasPrefix("note_") || rhythm.hasPrefix("rest_") else {
            return (.quarter, 0)
        }
        let after = rhythm.dropFirst(5)
        var i = after.startIndex
        var digits = ""
        while i < after.endIndex, after[i].isNumber {
            digits.append(after[i])
            i = after.index(after: i)
        }
        let denom = Int(digits) ?? 4
        var dots = 0
        while i < after.endIndex, after[i] == "." {
            dots += 1
            i = after.index(after: i)
        }
        let type: NoteType
        switch denom {
        case 1: type = .whole
        case 2: type = .half
        case 4: type = .quarter
        case 8: type = .eighth
        case 16: type = .sixteenth
        default:
            let base = 4.0 / Double(max(denom, 1))
            if base >= 3.5 { type = .whole }
            else if base >= 1.5 { type = .half }
            else if base >= 0.75 { type = .quarter }
            else if base >= 0.375 { type = .eighth }
            else { type = .sixteenth }
        }
        return (type, dots)
    }

    /// Rebuild written pitch from tokens2events name (`F#4`, `B-3`, `C4`) + midi.
    private static func pitchFromMIDIName(midi: Int, name: String) -> Pitch? {
        guard let letter = name.first,
              let step = PitchStep(rawValue: String(letter))
        else { return nil }
        var i = name.index(after: name.startIndex)
        var alter = 0
        if i < name.endIndex {
            if name[i] == "#" {
                alter = 1
                i = name.index(after: i)
                if i < name.endIndex, name[i] == "#" {
                    alter = 2
                    i = name.index(after: i)
                }
            } else if name[i] == "-" {
                alter = -1
                i = name.index(after: i)
                if i < name.endIndex, name[i] == "-" {
                    alter = -2
                    i = name.index(after: i)
                }
            }
        }
        let octv = Int(name[i...]) ?? ((midi / 12) - 1)
        var pitch = Pitch(step: step, alter: alter, octave: octv)
        // Ensure midi matches (spelling already from tokens2events).
        if pitch.midiNumber != midi {
            let natural = (octv + 1) * 12 + step.semitoneOffset
            pitch.alter = midi - natural
        }
        return pitch
    }
}
