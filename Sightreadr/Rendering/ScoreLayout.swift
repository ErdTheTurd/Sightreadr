import CoreGraphics
import Foundation
import SwiftUI

/// Geometry constants for the Canvas engraver.
struct ScoreLayoutMetrics: Sendable {
    var staffSpace: CGFloat = 9.5
    var systemGap: CGFloat = 36
    var staffGap: CGFloat = 28
    var leftMargin: CGFloat = 28
    var rightMargin: CGFloat = 28
    var topMargin: CGFloat = 20
    var titleBlockHeight: CGFloat = 72
    var minNoteGap: CGFloat = 14
    var beatWidth: CGFloat = 28

    var glyphSize: CGFloat { staffSpace * 4 }
    var staffHeight: CGFloat { staffSpace * 4 }
}

/// One drawable command produced by the layout pass.
enum ScoreDrawCommand: Sendable {
    case glyph(Character, CGPoint, Bool /*highlighted*/)
    case staffLines(origin: CGPoint, width: CGFloat)
    case ledgerLine(midX: CGFloat, y: CGFloat, halfWidth: CGFloat)
    case stem(from: CGPoint, to: CGPoint, highlighted: Bool)
    case barline(x: CGFloat, top: CGFloat, bottom: CGFloat, thick: Bool)
    case finalBarline(x: CGFloat, top: CGFloat, bottom: CGFloat)
    case brace(x: CGFloat, top: CGFloat, bottom: CGFloat)
    case highlightBand(CGRect)
    case tie(from: CGPoint, to: CGPoint, upward: Bool, highlighted: Bool)
}

struct LaidOutSystem: Sendable {
    var index: Int
    var frame: CGRect
    var measureIndices: [Int]
    var noteIDs: Set<Int>
    var commands: [ScoreDrawCommand]
}

struct LaidOutScore: Sendable {
    var title: String
    var composer: String
    var contentSize: CGSize
    var systems: [LaidOutSystem]
    var metrics: ScoreLayoutMetrics
}

/// Lays a `Score` into wrapping systems for SwiftUI `Canvas` drawing.
enum ScoreLayout {

    static func layout(
        score: Score,
        width: CGFloat,
        highlightedIDs: Set<Int> = [],
        metrics: ScoreLayoutMetrics = ScoreLayoutMetrics()
    ) -> LaidOutScore {
        let usable = max(120, width - metrics.leftMargin - metrics.rightMargin)
        let staffCount = max(1, score.staffCount)
        let measureWidths = score.measures.map { estimatedWidth(of: $0, in: score, metrics: metrics) }

        var systems: [LaidOutSystem] = []
        var measureIndex = 0
        var systemIndex = 0
        var cursorY = metrics.topMargin + metrics.titleBlockHeight

        while measureIndex < score.measures.count {
            var packed: [Int] = []
            var used: CGFloat = 0
            let leadMeasure = score.measures[measureIndex]
            let showTime = shouldShowTimeSignature(
                score: score,
                measureIndex: measureIndex,
                systemIndex: systemIndex
            )
            let preface = prefaceWidth(
                showTime: showTime,
                staffCount: staffCount,
                measure: leadMeasure,
                metrics: metrics
            )

            while measureIndex < score.measures.count {
                let w = measureWidths[measureIndex]
                let next = used + (packed.isEmpty ? preface : 0) + w
                if !packed.isEmpty && next > usable { break }
                packed.append(measureIndex)
                used = next
                measureIndex += 1
            }

            if packed.isEmpty {
                packed = [measureIndex]
                measureIndex += 1
            }

            let systemHeight = systemContentHeight(staffCount: staffCount, metrics: metrics)
            let frame = CGRect(
                x: metrics.leftMargin,
                y: cursorY,
                width: usable,
                height: systemHeight
            )
            let built = buildSystem(
                score: score,
                measureIndices: packed,
                systemIndex: systemIndex,
                frame: frame,
                showTime: showTime,
                highlightedIDs: highlightedIDs,
                metrics: metrics
            )
            systems.append(built)
            cursorY += systemHeight + metrics.systemGap
            systemIndex += 1
        }

        let contentHeight = max(cursorY + metrics.topMargin, 200)
        return LaidOutScore(
            title: score.title,
            composer: score.composer,
            contentSize: CGSize(width: width, height: contentHeight),
            systems: systems,
            metrics: metrics
        )
    }

    // MARK: - Width estimation

    private static func estimatedWidth(
        of measure: Measure,
        in score: Score,
        metrics: ScoreLayoutMetrics
    ) -> CGFloat {
        let notes = score.notes.filter { $0.measureIndex == measure.index && !$0.isChord }
        var width: CGFloat = metrics.minNoteGap * 2
        if notes.isEmpty {
            width += metrics.beatWidth * CGFloat(measure.lengthBeats)
        } else {
            for note in notes {
                width += max(metrics.minNoteGap, CGFloat(note.durationBeats) * metrics.beatWidth)
            }
        }
        return max(48, width)
    }

    private static func prefaceWidth(
        showTime: Bool,
        staffCount: Int,
        measure: Measure,
        metrics: ScoreLayoutMetrics
    ) -> CGFloat {
        var w: CGFloat = metrics.staffSpace * 4.5 // clef
        // Key signature on every system (standard engraving).
        let fifths = abs(measure.attributes.key.fifths)
        w += CGFloat(fifths) * metrics.staffSpace * 1.1
        if showTime {
            w += metrics.staffSpace * 3.2 // time
        }
        if staffCount > 1 {
            w += metrics.staffSpace * 1.2 // brace inset
        }
        return w
    }

    /// Time signature on the first system, and again wherever it changes.
    private static func shouldShowTimeSignature(
        score: Score,
        measureIndex: Int,
        systemIndex: Int
    ) -> Bool {
        if systemIndex == 0 { return true }
        guard measureIndex > 0 else { return true }
        let current = score.measures[measureIndex].attributes.time
        let previous = score.measures[measureIndex - 1].attributes.time
        return current != previous
    }

    private static func systemContentHeight(staffCount: Int, metrics: ScoreLayoutMetrics) -> CGFloat {
        let staves = CGFloat(staffCount) * metrics.staffHeight
        let gaps = CGFloat(max(0, staffCount - 1)) * metrics.staffGap
        return staves + gaps + metrics.staffSpace * 3 // ledger room
    }

    // MARK: - System build

    private static func buildSystem(
        score: Score,
        measureIndices: [Int],
        systemIndex: Int,
        frame: CGRect,
        showTime: Bool,
        highlightedIDs: Set<Int>,
        metrics: ScoreLayoutMetrics
    ) -> LaidOutSystem {
        var commands: [ScoreDrawCommand] = []
        var noteIDs = Set<Int>()
        let staffCount = max(1, score.staffCount)
        let staffOrigins = staffOrigins(in: frame, staffCount: staffCount, metrics: metrics)

        if staffCount > 1 {
            let top = staffOrigins[0].y
            let bottom = staffOrigins[1].y + metrics.staffHeight
            commands.append(.brace(x: frame.minX - 4, top: top, bottom: bottom))
        }

        for origin in staffOrigins {
            commands.append(.staffLines(origin: origin, width: frame.width))
        }

        let firstMeasure = score.measures[measureIndices[0]]
        var x = frame.minX + (staffCount > 1 ? metrics.staffSpace * 1.2 : 0)

        // Clefs — G origin on line 2 (pos 2), F origin on line 4 (pos 6)
        for (staffNum, origin) in staffOrigins.enumerated() {
            let staff = staffNum + 1
            let clef = firstMeasure.attributes.clefs[staff]
                ?? (staff == 2 ? Clef(sign: "F", line: 4, staff: 2) : Clef())
            let isFClef = clef.sign.uppercased() == "F"
            let glyph = isFClef ? SMuFL.fClef : SMuFL.gClef
            let clefY = staffY(position: isFClef ? 6 : 2, staffOriginY: origin.y, metrics: metrics)
            commands.append(.glyph(glyph, CGPoint(x: x + metrics.staffSpace * 0.2, y: clefY), false))
        }
        x += metrics.staffSpace * 4.2

        // Key signature on every system; time only on first / at changes.
        x = appendKeySignature(
            fifths: firstMeasure.attributes.key.fifths,
            clefs: firstMeasure.attributes.clefs,
            staffOrigins: staffOrigins,
            startX: x,
            metrics: metrics,
            commands: &commands
        )
        if showTime {
            x = appendTimeSignature(
                time: firstMeasure.attributes.time,
                staffOrigins: staffOrigins,
                startX: x,
                metrics: metrics,
                commands: &commands
            )
        }

        let contentStart = x
        let remaining = frame.maxX - contentStart
        let widths = measureIndices.map { estimatedWidth(of: score.measures[$0], in: score, metrics: metrics) }
        let totalW = widths.reduce(0, +)
        let scale = totalW > 0 ? max(0.55, remaining / totalW) : 1

        var measureX = contentStart
        var notePositions: [Int: CGPoint] = [:]
        var noteStemUp: [Int: Bool] = [:]

        for (offset, mi) in measureIndices.enumerated() {
            let measure = score.measures[mi]
            let mw = widths[offset] * scale
            let isLastOverall = mi == score.measures.count - 1

            layoutMeasure(
                measure: measure,
                score: score,
                originX: measureX,
                width: mw,
                staffOrigins: staffOrigins,
                highlightedIDs: highlightedIDs,
                metrics: metrics,
                commands: &commands,
                noteIDs: &noteIDs,
                notePositions: &notePositions,
                noteStemUp: &noteStemUp
            )

            let top = staffOrigins.first!.y
            let bottom = staffOrigins.last!.y + metrics.staffHeight
            let barX = measureX + mw
            if isLastOverall {
                commands.append(.finalBarline(x: barX, top: top, bottom: bottom))
            } else {
                commands.append(.barline(x: barX, top: top, bottom: bottom, thick: false))
            }
            measureX += mw
        }

        // Highlight bands from note positions
        for (id, point) in notePositions where highlightedIDs.contains(id) {
            let band = CGRect(
                x: point.x - metrics.staffSpace * 1.1,
                y: frame.minY - metrics.staffSpace * 0.4,
                width: metrics.staffSpace * 2.4,
                height: frame.height + metrics.staffSpace * 0.8
            )
            commands.insert(.highlightBand(band), at: 0)
        }

        // Ties
        appendTies(
            score: score,
            measureIndices: measureIndices,
            notePositions: notePositions,
            noteStemUp: noteStemUp,
            highlightedIDs: highlightedIDs,
            commands: &commands
        )

        return LaidOutSystem(
            index: systemIndex,
            frame: frame,
            measureIndices: measureIndices,
            noteIDs: noteIDs,
            commands: commands
        )
    }

    private static func staffOrigins(
        in frame: CGRect,
        staffCount: Int,
        metrics: ScoreLayoutMetrics
    ) -> [CGPoint] {
        var origins: [CGPoint] = []
        let startY = frame.minY + metrics.staffSpace * 1.5
        for i in 0..<staffCount {
            let y = startY + CGFloat(i) * (metrics.staffHeight + metrics.staffGap)
            origins.append(CGPoint(x: frame.minX, y: y))
        }
        return origins
    }

    // MARK: - Key / time

    private static let sharpOrder: [(PitchStep, Int)] = [
        (.f, 1), (.c, 1), (.g, 1), (.d, 1), (.a, 1), (.e, 1), (.b, 1),
    ]
    private static let flatOrder: [(PitchStep, Int)] = [
        (.b, -1), (.e, -1), (.a, -1), (.d, -1), (.g, -1), (.c, -1), (.f, -1),
    ]

    /// Default octave for key-signature accidentals on treble / bass.
    private static func keySigOctave(step: PitchStep, sharp: Bool, clefSign: String) -> Int {
        if clefSign.uppercased() == "F" {
            // Bass: F♯3, C♯3, G♯3, D♯3, A♯2, E♯3, B♯2 / Bb2, Eb3, Ab2, Db3, Gb2, Cb3, Fb2
            switch (step, sharp) {
            case (.f, true): return 3
            case (.c, true): return 3
            case (.g, true): return 3
            case (.d, true): return 3
            case (.a, true): return 2
            case (.e, true): return 3
            case (.b, true): return 2
            case (.b, false): return 2
            case (.e, false): return 3
            case (.a, false): return 2
            case (.d, false): return 3
            case (.g, false): return 2
            case (.c, false): return 3
            case (.f, false): return 2
            default: return 3
            }
        } else {
            // Treble: F♯5, C♯5, G♯5, D♯5, A♯4, E♯5, B♯4 / Bb4, Eb5, Ab4, Db5, Gb4, Cb5, Fb4
            switch (step, sharp) {
            case (.f, true): return 5
            case (.c, true): return 5
            case (.g, true): return 5
            case (.d, true): return 5
            case (.a, true): return 4
            case (.e, true): return 5
            case (.b, true): return 4
            case (.b, false): return 4
            case (.e, false): return 5
            case (.a, false): return 4
            case (.d, false): return 5
            case (.g, false): return 4
            case (.c, false): return 5
            case (.f, false): return 4
            default: return 5
            }
        }
    }

    private static func appendKeySignature(
        fifths: Int,
        clefs: [Int: Clef],
        staffOrigins: [CGPoint],
        startX: CGFloat,
        metrics: ScoreLayoutMetrics,
        commands: inout [ScoreDrawCommand]
    ) -> CGFloat {
        guard fifths != 0 else { return startX + metrics.staffSpace * 0.4 }
        let count = min(7, abs(fifths))
        let sharp = fifths > 0
        let order = sharp ? sharpOrder : flatOrder
        let glyph = sharp ? SMuFL.accidentalSharp : SMuFL.accidentalFlat
        var x = startX

        for i in 0..<count {
            let (step, _) = order[i]
            for (staffIdx, origin) in staffOrigins.enumerated() {
                let staff = staffIdx + 1
                let clef = clefs[staff] ?? (staff == 2 ? Clef(sign: "F", line: 4, staff: 2) : Clef())
                let octave = keySigOctave(step: step, sharp: sharp, clefSign: clef.sign)
                let pitch = Pitch(step: step, alter: 0, octave: octave)
                let y = staffY(pitch: pitch, clef: clef, staffOriginY: origin.y, metrics: metrics)
                commands.append(.glyph(glyph, CGPoint(x: x, y: y), false))
            }
            x += metrics.staffSpace * 1.05
        }
        return x + metrics.staffSpace * 0.5
    }

    private static func appendTimeSignature(
        time: TimeSignature,
        staffOrigins: [CGPoint],
        startX: CGFloat,
        metrics: ScoreLayoutMetrics,
        commands: inout [ScoreDrawCommand]
    ) -> CGFloat {
        var x = startX
        let beatsStr = String(time.beats)
        let typeStr = String(time.beatType)
        for origin in staffOrigins {
            // Digits centred on middle line: top at mid−1sp (pos 6), bottom at mid+1sp (pos 2)
            let topY = staffY(position: 6, staffOriginY: origin.y, metrics: metrics)
            let botY = staffY(position: 2, staffOriginY: origin.y, metrics: metrics)
            var dx: CGFloat = 0
            for ch in beatsStr {
                if let d = ch.wholeNumberValue {
                    commands.append(.glyph(SMuFL.timeSigDigit(d), CGPoint(x: x + dx, y: topY), false))
                    dx += metrics.staffSpace * 1.1
                }
            }
            dx = 0
            for ch in typeStr {
                if let d = ch.wholeNumberValue {
                    commands.append(.glyph(SMuFL.timeSigDigit(d), CGPoint(x: x + dx, y: botY), false))
                    dx += metrics.staffSpace * 1.1
                }
            }
        }
        let digits = max(beatsStr.count, typeStr.count)
        return x + CGFloat(digits) * metrics.staffSpace * 1.1 + metrics.staffSpace * 0.8
    }

    // MARK: - Measure notes

    private static func layoutMeasure(
        measure: Measure,
        score: Score,
        originX: CGFloat,
        width: CGFloat,
        staffOrigins: [CGPoint],
        highlightedIDs: Set<Int>,
        metrics: ScoreLayoutMetrics,
        commands: inout [ScoreDrawCommand],
        noteIDs: inout Set<Int>,
        notePositions: inout [Int: CGPoint],
        noteStemUp: inout [Int: Bool]
    ) {
        let notes = score.notes.filter { $0.measureIndex == measure.index }
        let nonChord = notes.filter { !$0.isChord }
        let padding = metrics.minNoteGap
        let inner = max(1, width - padding * 2)

        // Accidental state per staff+step within the measure
        var alterState: [String: Int] = [:]
        let keyAlters = keySignatureAlters(fifths: measure.attributes.key.fifths)
        for (step, alter) in keyAlters {
            for staff in 1...max(1, score.staffCount) {
                alterState["\(staff)-\(step.rawValue)"] = alter
            }
        }

        for note in nonChord {
            let rel = measure.lengthBeats > 0
                ? (note.onsetBeats - measure.startBeat) / measure.lengthBeats
                : 0
            let nx = originX + padding + CGFloat(rel) * inner
            let staffIdx = max(0, min(staffOrigins.count - 1, note.staff - 1))
            let origin = staffOrigins[staffIdx]
            let clef = measure.attributes.clefs[note.staff]
                ?? (note.staff == 2 ? Clef(sign: "F", line: 4, staff: 2) : Clef())
            let highlighted = highlightedIDs.contains(note.id)
            noteIDs.insert(note.id)

            if let pitch = note.pitch {
                let y = staffY(pitch: pitch, clef: clef, staffOriginY: origin.y, metrics: metrics)
                notePositions[note.id] = CGPoint(x: nx, y: y)

                let head = SMuFL.notehead(for: note.type)
                let noteheadWidth = BravuraGlyph.advance(for: head, size: metrics.glyphSize)
                let headMidX = nx + noteheadWidth * 0.5

                // Ledger lines
                appendLedgers(
                    pitch: pitch,
                    clef: clef,
                    midX: headMidX,
                    staffOriginY: origin.y,
                    metrics: metrics,
                    commands: &commands
                )

                // Accidental if needed
                let key = "\(note.staff)-\(pitch.step.rawValue)"
                let current = alterState[key] ?? 0
                if pitch.alter != current {
                    if let acc = SMuFL.accidental(alter: pitch.alter) {
                        commands.append(.glyph(acc, CGPoint(x: nx - metrics.staffSpace * 1.15, y: y), highlighted))
                    }
                    alterState[key] = pitch.alter
                }

                commands.append(.glyph(head, CGPoint(x: nx, y: y), highlighted))

                let stemUp = shouldStemUp(pitch: pitch, clef: clef)
                noteStemUp[note.id] = stemUp

                // Chord heads share stem
                let chordNotes = notes.filter {
                    $0.isChord && $0.onsetBeats == note.onsetBeats && $0.staff == note.staff && $0.voice == note.voice
                }
                var stemPitches = [pitch]
                for cn in chordNotes {
                    guard let cp = cn.pitch else { continue }
                    noteIDs.insert(cn.id)
                    let cy = staffY(pitch: cp, clef: clef, staffOriginY: origin.y, metrics: metrics)
                    notePositions[cn.id] = CGPoint(x: nx, y: cy)
                    let ch = highlightedIDs.contains(cn.id)
                    appendLedgers(
                        pitch: cp,
                        clef: clef,
                        midX: headMidX,
                        staffOriginY: origin.y,
                        metrics: metrics,
                        commands: &commands
                    )
                    let ckey = "\(cn.staff)-\(cp.step.rawValue)"
                    let ccur = alterState[ckey] ?? 0
                    if cp.alter != ccur {
                        if let acc = SMuFL.accidental(alter: cp.alter) {
                            commands.append(.glyph(acc, CGPoint(x: nx - metrics.staffSpace * 1.15, y: cy), ch))
                        }
                        alterState[ckey] = cp.alter
                    }
                    commands.append(.glyph(SMuFL.notehead(for: cn.type), CGPoint(x: nx, y: cy), ch))
                    stemPitches.append(cp)
                    noteStemUp[cn.id] = stemUp
                }

                if note.type != .whole {
                    let ys = stemPitches.map {
                        staffY(pitch: $0, clef: clef, staffOriginY: origin.y, metrics: metrics)
                    }
                    let extreme = stemUp ? (ys.min() ?? y) : (ys.max() ?? y)
                    let stemLen = metrics.staffSpace * 3.5
                    // Stem up at right edge of notehead; stem down at left edge
                    let stemX = stemUp ? nx + noteheadWidth : nx
                    let stemEndY = stemUp ? extreme - stemLen : extreme + stemLen
                    commands.append(
                        .stem(
                            from: CGPoint(x: stemX, y: extreme),
                            to: CGPoint(x: stemX, y: stemEndY),
                            highlighted: highlighted
                        )
                    )
                    if note.type == .eighth || note.type == .sixteenth {
                        let flag: Character
                        switch (note.type, stemUp) {
                        case (.sixteenth, true): flag = SMuFL.flag16thUp
                        case (.sixteenth, false): flag = SMuFL.flag16thDown
                        case (_, true): flag = SMuFL.flag8thUp
                        case (_, false): flag = SMuFL.flag8thDown
                        }
                        commands.append(.glyph(flag, CGPoint(x: stemX, y: stemEndY), highlighted))
                    }
                }

                if note.dots > 0 {
                    let topMost = stemPitches
                        .map { staffY(pitch: $0, clef: clef, staffOriginY: origin.y, metrics: metrics) }
                        .min() ?? y
                    for d in 0..<note.dots {
                        let dx = noteheadWidth + metrics.staffSpace * 0.35 + CGFloat(d) * metrics.staffSpace * 0.7
                        commands.append(.glyph(SMuFL.augmentationDot, CGPoint(x: nx + dx, y: topMost), highlighted))
                    }
                }
            } else {
                // Rest — whole hangs from 4th line; half sits on middle; others centred on middle
                let restPosition: Int
                switch note.type {
                case .whole: restPosition = 6
                case .half: restPosition = 4
                default: restPosition = 4
                }
                let restY = staffY(position: restPosition, staffOriginY: origin.y, metrics: metrics)
                notePositions[note.id] = CGPoint(x: nx, y: restY)
                commands.append(.glyph(SMuFL.rest(for: note.type), CGPoint(x: nx, y: restY), false))
                if note.dots > 0 {
                    for d in 0..<note.dots {
                        let dx = metrics.staffSpace * 1.6 + CGFloat(d) * metrics.staffSpace * 0.7
                        commands.append(.glyph(SMuFL.augmentationDot, CGPoint(x: nx + dx, y: restY), false))
                    }
                }
            }
        }
    }

    private static func appendTies(
        score: Score,
        measureIndices: [Int],
        notePositions: [Int: CGPoint],
        noteStemUp: [Int: Bool],
        highlightedIDs: Set<Int>,
        commands: inout [ScoreDrawCommand]
    ) {
        let indexSet = Set(measureIndices)
        for note in score.notes where note.tieStart && note.pitch != nil && indexSet.contains(note.measureIndex) {
            guard let from = notePositions[note.id] else { continue }
            let candidates = score.notes.filter {
                $0.id > note.id
                    && $0.tieStop
                    && $0.staff == note.staff
                    && $0.voice == note.voice
                    && $0.pitch?.midiNumber == note.pitch?.midiNumber
            }
            guard let next = candidates.first, let to = notePositions[next.id] else { continue }
            let upward = !(noteStemUp[note.id] ?? true)
            let hi = highlightedIDs.contains(note.id) || highlightedIDs.contains(next.id)
            commands.append(.tie(from: from, to: to, upward: upward, highlighted: hi))
        }
    }

    // MARK: - Pitch → staff Y

    private static func diatonicIndex(_ pitch: Pitch) -> Int {
        pitch.octave * 7 + pitch.step.letterIndex
    }

    /// Bottom staff line diatonic index for a clef.
    private static func bottomLineDiatonic(clef: Clef) -> Int {
        if clef.sign.uppercased() == "F" {
            // Bass: bottom line G2
            return 2 * 7 + PitchStep.g.letterIndex
        }
        // Treble: bottom line E4
        return 4 * 7 + PitchStep.e.letterIndex
    }

    /// Staff Y for a half-space position. Position 0 = bottom line; each step = ½ staff space upward.
    static func staffY(
        position: Int,
        staffOriginY: CGFloat,
        metrics: ScoreLayoutMetrics
    ) -> CGFloat {
        staffOriginY + metrics.staffHeight - CGFloat(position) * (metrics.staffSpace * 0.5)
    }

    static func staffY(
        pitch: Pitch,
        clef: Clef,
        staffOriginY: CGFloat,
        metrics: ScoreLayoutMetrics
    ) -> CGFloat {
        let position = diatonicIndex(pitch) - bottomLineDiatonic(clef: clef)
        return staffY(position: position, staffOriginY: staffOriginY, metrics: metrics)
    }

    private static func shouldStemUp(pitch: Pitch, clef: Clef) -> Bool {
        let position = diatonicIndex(pitch) - bottomLineDiatonic(clef: clef)
        // Below middle line (pos 4) → stem up; at or above → stem down
        return position < 4
    }

    private static func appendLedgers(
        pitch: Pitch,
        clef: Clef,
        midX: CGFloat,
        staffOriginY: CGFloat,
        metrics: ScoreLayoutMetrics,
        commands: inout [ScoreDrawCommand]
    ) {
        let steps = diatonicIndex(pitch) - bottomLineDiatonic(clef: clef)
        let half = metrics.staffSpace * 0.9
        // Above staff (steps > 8)
        if steps > 8 {
            var s = 10
            while s <= steps {
                if s % 2 == 0 {
                    let y = staffY(position: s, staffOriginY: staffOriginY, metrics: metrics)
                    commands.append(.ledgerLine(midX: midX, y: y, halfWidth: half))
                }
                s += 1
            }
        }
        // Below staff (steps < 0)
        if steps < 0 {
            var s = -2
            while s >= steps {
                if s % 2 == 0 {
                    let y = staffY(position: s, staffOriginY: staffOriginY, metrics: metrics)
                    commands.append(.ledgerLine(midX: midX, y: y, halfWidth: half))
                }
                s -= 1
            }
        }
    }

    private static func keySignatureAlters(fifths: Int) -> [PitchStep: Int] {
        var map: [PitchStep: Int] = [:]
        if fifths > 0 {
            for i in 0..<fifths {
                map[sharpOrder[i].0] = 1
            }
        } else if fifths < 0 {
            for i in 0..<(-fifths) {
                map[flatOrder[i].0] = -1
            }
        }
        return map
    }
}
