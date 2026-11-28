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

    /// Optical black/half notehead width used for stem attachment and min gap.
    var noteheadWidth: CGFloat { staffSpace * 1.18 }
    var baseQuarterSpacing: CGFloat { staffSpace * 2.5 }
    var minOnsetGap: CGFloat { noteheadWidth + staffSpace * 1.0 }
    var measureLeftPad: CGFloat { staffSpace * 0.8 }
    var measureRightPad: CGFloat { staffSpace * 0.6 }
    var accidentalRoom: CGFloat { staffSpace * 1.0 }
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
    case selectionHalo(CGRect)
    case measureWarning(CGRect)
    case tie(from: CGPoint, to: CGPoint, upward: Bool, highlighted: Bool)
}

/// Hit target for a laid-out note or rest, with stable identity back to the model.
struct LaidOutNoteHit: Sendable, Identifiable, Hashable {
    /// Index into `Score.notes` (stable for the current score snapshot).
    var eventIndex: Int
    /// `NoteEvent.id`.
    var noteID: Int
    /// Staff / part number (1-based).
    var staff: Int
    var measureIndex: Int
    /// Hit frame in the layout (canvas) coordinate space.
    var frame: CGRect

    var id: Int { eventIndex }
}

/// Horizontal band of a measure within a system (for fullness markers).
struct LaidOutMeasureBand: Sendable, Hashable {
    var measureIndex: Int
    var frame: CGRect
}

struct LaidOutSystem: Sendable {
    var index: Int
    var frame: CGRect
    var measureIndices: [Int]
    var noteIDs: Set<Int>
    var noteHits: [LaidOutNoteHit]
    var measureBands: [LaidOutMeasureBand]
    var commands: [ScoreDrawCommand]
}

struct LaidOutScore: Sendable {
    var title: String
    var composer: String
    var contentSize: CGSize
    var systems: [LaidOutSystem]
    var metrics: ScoreLayoutMetrics

    var allNoteHits: [LaidOutNoteHit] {
        systems.flatMap(\.noteHits)
    }

    var allMeasureBands: [LaidOutMeasureBand] {
        systems.flatMap(\.measureBands)
    }

    func noteHit(at point: CGPoint) -> LaidOutNoteHit? {
        // Prefer the closest hit whose frame contains the point (or is near it).
        var best: (LaidOutNoteHit, CGFloat)?
        for hit in allNoteHits {
            let expanded = hit.frame.insetBy(dx: -4, dy: -4)
            guard expanded.contains(point) else { continue }
            let dx = point.x - hit.frame.midX
            let dy = point.y - hit.frame.midY
            let dist = dx * dx + dy * dy
            if best == nil || dist < best!.1 {
                best = (hit, dist)
            }
        }
        return best?.0
    }
}

/// One rhythmic column inside a measure (aligned across staves).
private struct OnsetColumn: Sendable {
    var onset: Double
    /// Duration in quarter-note beats used for proportional spacing.
    var spacingDuration: Double
    var needsAccidental: Bool
}

/// Lays a `Score` into wrapping systems for SwiftUI `Canvas` drawing.
enum ScoreLayout {

    static func layout(
        score: Score,
        width: CGFloat,
        highlightedIDs: Set<Int> = [],
        selectedIDs: Set<Int> = [],
        irregularMeasureIndices: Set<Int> = [],
        metrics: ScoreLayoutMetrics = ScoreLayoutMetrics()
    ) -> LaidOutScore {
        let usable = max(120, width - metrics.leftMargin - metrics.rightMargin)
        let staffCount = max(1, score.staffCount)
        let measureWidths = score.measures.map { naturalWidth(of: $0, in: score, metrics: metrics) }
        let accentIDs = highlightedIDs.union(selectedIDs)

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

            let isLastSystem = measureIndex >= score.measures.count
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
                naturalWidths: packed.map { measureWidths[$0] },
                systemIndex: systemIndex,
                isLastSystem: isLastSystem,
                frame: frame,
                showTime: showTime,
                highlightedIDs: accentIDs,
                selectedIDs: selectedIDs,
                irregularMeasureIndices: irregularMeasureIndices,
                metrics: metrics
            )
            systems.append(built)
            cursorY += systemHeight + metrics.systemGap
            systemIndex += 1
        }

        #if DEBUG
        debugLogLayout(systems: systems, width: width)
        #endif

        let contentHeight = max(cursorY + metrics.topMargin, 200)
        return LaidOutScore(
            title: score.title,
            composer: score.composer,
            contentSize: CGSize(width: width, height: contentHeight),
            systems: systems,
            metrics: metrics
        )
    }

    #if DEBUG
    nonisolated private static func debugLogLayout(systems: [LaidOutSystem], width: CGFloat) {
        let bars = systems.map(\.measureIndices.count)
        let list = bars.map(String.init).joined(separator: ", ")
        print("[Sightread] layout systems=\(systems.count) barsPerSystem=[\(list)] width=\(width)")
    }
    #endif

    // MARK: - Natural width (proportional spacing)

    /// Natural width of a measure from distinct-onset proportional spacing.
    private static func naturalWidth(
        of measure: Measure,
        in score: Score,
        metrics: ScoreLayoutMetrics
    ) -> CGFloat {
        let columns = onsetColumns(for: measure, in: score)
        if columns.isEmpty {
            let empty = metrics.baseQuarterSpacing * CGFloat(max(1, measure.lengthBeats))
            return metrics.measureLeftPad + empty + metrics.measureRightPad
        }
        var width = metrics.measureLeftPad + metrics.measureRightPad
        for col in columns {
            if col.needsAccidental {
                width += metrics.accidentalRoom
            }
            width += onsetSpacing(durationQuarters: col.spacingDuration, metrics: metrics)
        }
        return max(metrics.staffSpace * 4, width)
    }

    private static func onsetSpacing(durationQuarters: Double, metrics: ScoreLayoutMetrics) -> CGFloat {
        let d = max(0.0625, durationQuarters)
        let proportional = metrics.baseQuarterSpacing * CGFloat(pow(d, 0.6))
        return max(metrics.minOnsetGap, proportional)
    }

    private static func onsetColumns(
        for measure: Measure,
        in score: Score
    ) -> [OnsetColumn] {
        let notes = score.notes.filter { $0.measureIndex == measure.index }
        guard !notes.isEmpty else { return [] }

        let onsets = Array(Set(notes.map(\.onsetBeats))).sorted()
        var alterState: [String: Int] = [:]
        let keyAlters = keySignatureAlters(fifths: measure.attributes.key.fifths)
        for (step, alter) in keyAlters {
            for staff in 1...max(1, score.staffCount) {
                alterState["\(staff)-\(step.rawValue)"] = alter
            }
        }

        var columns: [OnsetColumn] = []
        for (i, onset) in onsets.enumerated() {
            let atOnset = notes.filter { abs($0.onsetBeats - onset) < 0.0001 }
            let shortestNote = atOnset.map(\.durationBeats).min() ?? 1
            let untilNext: Double
            if i + 1 < onsets.count {
                untilNext = max(0.0625, onsets[i + 1] - onset)
            } else {
                let remain = (measure.startBeat + measure.lengthBeats) - onset
                untilNext = max(0.0625, remain > 1e-9 ? remain : shortestNote)
            }
            // Spacing for the onset's duration until the next onset (or measure end).
            let spacingDuration = untilNext

            var needsAccidental = false
            for note in atOnset {
                guard let pitch = note.pitch else { continue }
                let key = "\(note.staff)-\(pitch.step.rawValue)"
                let current = alterState[key] ?? 0
                if pitch.alter != current {
                    needsAccidental = true
                    alterState[key] = pitch.alter
                }
            }
            columns.append(
                OnsetColumn(
                    onset: onset,
                    spacingDuration: spacingDuration,
                    needsAccidental: needsAccidental
                )
            )
        }
        return columns
    }

    /// X positions of each onset within a measure of `width` (scaled from natural).
    private static func onsetXPositions(
        columns: [OnsetColumn],
        originX: CGFloat,
        width: CGFloat,
        metrics: ScoreLayoutMetrics
    ) -> [Double: CGFloat] {
        guard !columns.isEmpty else { return [:] }

        let naturalSpacings: [CGFloat] = columns.map { col in
            var w = onsetSpacing(durationQuarters: col.spacingDuration, metrics: metrics)
            if col.needsAccidental { w += metrics.accidentalRoom }
            return w
        }
        let naturalInner = naturalSpacings.reduce(0, +)
        let available = max(1, width - metrics.measureLeftPad - metrics.measureRightPad)
        let scale = naturalInner > 0 ? available / naturalInner : 1

        var x = originX + metrics.measureLeftPad
        var map: [Double: CGFloat] = [:]
        for col in columns {
            if col.needsAccidental {
                x += metrics.accidentalRoom * scale
            }
            map[col.onset] = x
            let space = onsetSpacing(durationQuarters: col.spacingDuration, metrics: metrics) * scale
            x += space
        }
        return map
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
        naturalWidths: [CGFloat],
        systemIndex: Int,
        isLastSystem: Bool,
        frame: CGRect,
        showTime: Bool,
        highlightedIDs: Set<Int>,
        selectedIDs: Set<Int>,
        irregularMeasureIndices: Set<Int>,
        metrics: ScoreLayoutMetrics
    ) -> LaidOutSystem {
        var commands: [ScoreDrawCommand] = []
        var noteIDs = Set<Int>()
        var noteHits: [LaidOutNoteHit] = []
        var measureBands: [LaidOutMeasureBand] = []
        let staffCount = max(1, score.staffCount)
        let staffOrigins = staffOrigins(in: frame, staffCount: staffCount, metrics: metrics)

        if staffCount > 1 {
            let top = staffOrigins[0].y
            let bottom = staffOrigins[1].y + metrics.staffHeight
            commands.append(.brace(x: frame.minX - 4, top: top, bottom: bottom))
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
        let totalNatural = naturalWidths.reduce(0, +)
        let rawScale = totalNatural > 0 ? remaining / totalNatural : 1
        // Non-last systems justify flush; last system stretches at most 1.3× (ragged if leftover).
        let scale: CGFloat
        if isLastSystem {
            scale = rawScale > 1 ? min(rawScale, 1.3) : rawScale
        } else {
            scale = rawScale
        }

        var measureX = contentStart
        var notePositions: [Int: CGPoint] = [:]
        var noteStemUp: [Int: Bool] = [:]

        for (offset, mi) in measureIndices.enumerated() {
            let measure = score.measures[mi]
            let mw = naturalWidths[offset] * scale
            let isLastOverall = mi == score.measures.count - 1
            let isLastOnSystem = offset == measureIndices.count - 1

            layoutMeasure(
                measure: measure,
                score: score,
                originX: measureX,
                width: mw,
                staffOrigins: staffOrigins,
                highlightedIDs: highlightedIDs,
                selectedIDs: selectedIDs,
                metrics: metrics,
                commands: &commands,
                noteIDs: &noteIDs,
                noteHits: &noteHits,
                notePositions: &notePositions,
                noteStemUp: &noteStemUp
            )

            let top = staffOrigins.first!.y
            let bottom = staffOrigins.last!.y + metrics.staffHeight
            let bandFrame = CGRect(
                x: measureX,
                y: top,
                width: mw,
                height: max(1, bottom - top)
            )
            measureBands.append(LaidOutMeasureBand(measureIndex: mi, frame: bandFrame))

            if irregularMeasureIndices.contains(mi) {
                let warning = CGRect(
                    x: measureX + metrics.staffSpace * 0.2,
                    y: bottom + metrics.staffSpace * 0.35,
                    width: max(0, mw - metrics.staffSpace * 0.4),
                    height: 1
                )
                commands.append(.measureWarning(warning))
            }

            // Justified (non-last) systems: rightmost barline sits flush at the right margin.
            let barX: CGFloat
            if !isLastSystem && isLastOnSystem {
                barX = frame.maxX
            } else {
                barX = measureX + mw
            }
            if isLastOverall {
                commands.append(.finalBarline(x: barX, top: top, bottom: bottom))
            } else {
                commands.append(.barline(x: barX, top: top, bottom: bottom, thick: false))
            }
            measureX += mw
        }

        // Staff lines end at the system's right barline (flush or ragged).
        let systemRightX = isLastSystem ? measureX : frame.maxX
        let staffWidth = max(0, systemRightX - frame.minX)
        for origin in staffOrigins {
            commands.insert(.staffLines(origin: origin, width: staffWidth), at: 0)
        }

        // Playback highlight bands (not selection — selection uses a notehead halo).
        for (id, point) in notePositions where highlightedIDs.contains(id) && !selectedIDs.contains(id) {
            let band = CGRect(
                x: point.x - metrics.staffSpace * 1.1,
                y: frame.minY - metrics.staffSpace * 0.4,
                width: metrics.staffSpace * 2.4,
                height: frame.height + metrics.staffSpace * 0.8
            )
            commands.insert(.highlightBand(band), at: 0)
        }

        // Ties (including cross-system half-ties)
        appendTies(
            score: score,
            measureIndices: measureIndices,
            notePositions: notePositions,
            noteStemUp: noteStemUp,
            highlightedIDs: highlightedIDs,
            contentStartX: contentStart,
            systemRightX: systemRightX,
            metrics: metrics,
            commands: &commands
        )

        return LaidOutSystem(
            index: systemIndex,
            frame: frame,
            measureIndices: measureIndices,
            noteIDs: noteIDs,
            noteHits: noteHits,
            measureBands: measureBands,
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
        selectedIDs: Set<Int>,
        metrics: ScoreLayoutMetrics,
        commands: inout [ScoreDrawCommand],
        noteIDs: inout Set<Int>,
        noteHits: inout [LaidOutNoteHit],
        notePositions: inout [Int: CGPoint],
        noteStemUp: inout [Int: Bool]
    ) {
        let notes = score.notes.enumerated().filter { $0.element.measureIndex == measure.index }
        let columns = onsetColumns(for: measure, in: score)
        let xByOnset = onsetXPositions(
            columns: columns,
            originX: originX,
            width: width,
            metrics: metrics
        )

        // Accidental state per staff+step within the measure
        var alterState: [String: Int] = [:]
        let keyAlters = keySignatureAlters(fifths: measure.attributes.key.fifths)
        for (step, alter) in keyAlters {
            for staff in 1...max(1, score.staffCount) {
                alterState["\(staff)-\(step.rawValue)"] = alter
            }
        }

        // Group non-chord notes by onset+staff+voice so chords share one stem.
        let nonChord = notes.filter { !$0.element.isChord }
        for (eventIndex, note) in nonChord {
            let nx = xByOnset[note.onsetBeats]
                ?? (originX + metrics.measureLeftPad)
            let staffIdx = max(0, min(staffOrigins.count - 1, note.staff - 1))
            let origin = staffOrigins[staffIdx]
            let clef = measure.attributes.clefs[note.staff]
                ?? (note.staff == 2 ? Clef(sign: "F", line: 4, staff: 2) : Clef())
            let highlighted = highlightedIDs.contains(note.id)
            let selected = selectedIDs.contains(note.id)
            noteIDs.insert(note.id)

            if let pitch = note.pitch {
                let y = staffY(pitch: pitch, clef: clef, staffOriginY: origin.y, metrics: metrics)
                notePositions[note.id] = CGPoint(x: nx, y: y)
                appendHit(
                    eventIndex: eventIndex,
                    note: note,
                    anchor: CGPoint(x: nx, y: y),
                    metrics: metrics,
                    noteHits: &noteHits
                )
                if selected {
                    appendSelectionHalo(at: CGPoint(x: nx, y: y), metrics: metrics, commands: &commands)
                }

                let head = SMuFL.notehead(for: note.type)
                let noteheadWidth = metrics.noteheadWidth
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

                // Accidental if needed (or forced by explicit written accidental)
                let key = "\(note.staff)-\(pitch.step.rawValue)"
                let current = alterState[key] ?? 0
                let forceAccidental = note.writtenAccidental != nil
                if forceAccidental || pitch.alter != current {
                    let alterToDraw = note.writtenAccidental?.alter ?? pitch.alter
                    if let acc = SMuFL.accidental(alter: alterToDraw) {
                        commands.append(
                            .glyph(acc, CGPoint(x: nx - metrics.staffSpace * 1.15, y: y), highlighted)
                        )
                    }
                    alterState[key] = pitch.alter
                }

                commands.append(.glyph(head, CGPoint(x: nx, y: y), highlighted))

                // Chord heads share stem
                let chordNotes = notes.filter {
                    $0.element.isChord
                        && $0.element.onsetBeats == note.onsetBeats
                        && $0.element.staff == note.staff
                        && $0.element.voice == note.voice
                }
                var stemPitches = [pitch]
                var anyHighlighted = highlighted
                for (chordEventIndex, cn) in chordNotes {
                    guard let cp = cn.pitch else { continue }
                    noteIDs.insert(cn.id)
                    let cy = staffY(pitch: cp, clef: clef, staffOriginY: origin.y, metrics: metrics)
                    notePositions[cn.id] = CGPoint(x: nx, y: cy)
                    appendHit(
                        eventIndex: chordEventIndex,
                        note: cn,
                        anchor: CGPoint(x: nx, y: cy),
                        metrics: metrics,
                        noteHits: &noteHits
                    )
                    let ch = highlightedIDs.contains(cn.id)
                    if ch { anyHighlighted = true }
                    if selectedIDs.contains(cn.id) {
                        appendSelectionHalo(at: CGPoint(x: nx, y: cy), metrics: metrics, commands: &commands)
                    }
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
                    let cForce = cn.writtenAccidental != nil
                    if cForce || cp.alter != ccur {
                        let alterToDraw = cn.writtenAccidental?.alter ?? cp.alter
                        if let acc = SMuFL.accidental(alter: alterToDraw) {
                            commands.append(
                                .glyph(acc, CGPoint(x: nx - metrics.staffSpace * 1.15, y: cy), ch)
                            )
                        }
                        alterState[ckey] = cp.alter
                    }
                    commands.append(.glyph(SMuFL.notehead(for: cn.type), CGPoint(x: nx, y: cy), ch))
                    stemPitches.append(cp)
                }

                // Stem direction: below middle line (pos < 4) → up; on or above → down.
                // Chords: direction from the head furthest from the middle (extreme position).
                let positions = stemPitches.map { diatonicIndex($0) - bottomLineDiatonic(clef: clef) }
                let extremePos = stemPitches.count > 1
                    ? (positions.max(by: { abs($0 - 4) < abs($1 - 4) }) ?? positions[0])
                    : positions[0]
                let stemUp = extremePos < 4
                noteStemUp[note.id] = stemUp
                for (_, cn) in chordNotes {
                    noteStemUp[cn.id] = stemUp
                }

                // Always emit for every non-whole note (highlighted and normal share this path).
                appendStemAndFlag(
                    noteType: note.type,
                    stemUp: stemUp,
                    stemPitches: stemPitches,
                    clef: clef,
                    staffOriginY: origin.y,
                    noteX: nx,
                    noteheadWidth: noteheadWidth,
                    highlighted: anyHighlighted,
                    metrics: metrics,
                    commands: &commands
                )

                if note.dots > 0 {
                    let topMost = stemPitches
                        .map { staffY(pitch: $0, clef: clef, staffOriginY: origin.y, metrics: metrics) }
                        .min() ?? y
                    for d in 0..<note.dots {
                        let dx = noteheadWidth + metrics.staffSpace * 0.35 + CGFloat(d) * metrics.staffSpace * 0.7
                        commands.append(
                            .glyph(SMuFL.augmentationDot, CGPoint(x: nx + dx, y: topMost), highlighted)
                        )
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
                appendHit(
                    eventIndex: eventIndex,
                    note: note,
                    anchor: CGPoint(x: nx, y: restY),
                    metrics: metrics,
                    noteHits: &noteHits
                )
                if selected {
                    appendSelectionHalo(at: CGPoint(x: nx, y: restY), metrics: metrics, commands: &commands)
                }
                commands.append(.glyph(SMuFL.rest(for: note.type), CGPoint(x: nx, y: restY), highlighted))
                if note.dots > 0 {
                    for d in 0..<note.dots {
                        let dx = metrics.staffSpace * 1.6 + CGFloat(d) * metrics.staffSpace * 0.7
                        commands.append(
                            .glyph(SMuFL.augmentationDot, CGPoint(x: nx + dx, y: restY), highlighted)
                        )
                    }
                }
            }
        }
    }

    private static func appendHit(
        eventIndex: Int,
        note: NoteEvent,
        anchor: CGPoint,
        metrics: ScoreLayoutMetrics,
        noteHits: inout [LaidOutNoteHit]
    ) {
        let w = metrics.staffSpace * 2.6
        let h = metrics.staffSpace * 3.0
        let frame = CGRect(
            x: anchor.x - metrics.staffSpace * 0.6,
            y: anchor.y - h * 0.5,
            width: w,
            height: h
        )
        noteHits.append(
            LaidOutNoteHit(
                eventIndex: eventIndex,
                noteID: note.id,
                staff: note.staff,
                measureIndex: note.measureIndex,
                frame: frame
            )
        )
    }

    private static func appendSelectionHalo(
        at point: CGPoint,
        metrics: ScoreLayoutMetrics,
        commands: inout [ScoreDrawCommand]
    ) {
        let side = metrics.staffSpace * 2.8
        let rect = CGRect(
            x: point.x - side * 0.25,
            y: point.y - side * 0.5,
            width: side,
            height: side
        )
        commands.insert(.selectionHalo(rect), at: 0)
    }

    /// Emits stem (and flag) for every non-whole note — highlighted or not.
    private static func appendStemAndFlag(
        noteType: NoteType,
        stemUp: Bool,
        stemPitches: [Pitch],
        clef: Clef,
        staffOriginY: CGFloat,
        noteX: CGFloat,
        noteheadWidth: CGFloat,
        highlighted: Bool,
        metrics: ScoreLayoutMetrics,
        commands: inout [ScoreDrawCommand]
    ) {
        guard noteType != .whole else { return }
        guard !stemPitches.isEmpty else { return }

        let ys = stemPitches.map {
            staffY(pitch: $0, clef: clef, staffOriginY: staffOriginY, metrics: metrics)
        }
        // Chord stems span from the far head through the near head, then 3.5sp beyond.
        let tipAnchor = stemUp ? (ys.min() ?? ys[0]) : (ys.max() ?? ys[0])
        let startY = stemUp ? (ys.max() ?? ys[0]) : (ys.min() ?? ys[0])

        let stemLen = metrics.staffSpace * 3.5
        let middleY = staffY(position: 4, staffOriginY: staffOriginY, metrics: metrics)
        // Up stem on RIGHT edge of notehead; down stem on LEFT edge.
        let stemX = stemUp ? noteX + noteheadWidth : noteX

        let stemEndY: CGFloat
        if stemUp {
            // Up 3.5sp from the highest head; extend further if needed to reach the middle line.
            stemEndY = min(tipAnchor - stemLen, middleY)
        } else {
            // Down 3.5sp from the lowest head.
            stemEndY = tipAnchor + stemLen
        }

        commands.append(
            .stem(
                from: CGPoint(x: stemX, y: startY),
                to: CGPoint(x: stemX, y: stemEndY),
                highlighted: highlighted
            )
        )

        if noteType == .eighth || noteType == .sixteenth {
            let flag: Character
            switch (noteType, stemUp) {
            case (.sixteenth, true): flag = SMuFL.flag16thUp
            case (.sixteenth, false): flag = SMuFL.flag16thDown
            case (_, true): flag = SMuFL.flag8thUp
            case (_, false): flag = SMuFL.flag8thDown
            }
            commands.append(.glyph(flag, CGPoint(x: stemX, y: stemEndY), highlighted))
        }
    }

    private static func appendTies(
        score: Score,
        measureIndices: [Int],
        notePositions: [Int: CGPoint],
        noteStemUp: [Int: Bool],
        highlightedIDs: Set<Int>,
        contentStartX: CGFloat,
        systemRightX: CGFloat,
        metrics: ScoreLayoutMetrics,
        commands: inout [ScoreDrawCommand]
    ) {
        let indexSet = Set(measureIndices)
        let half = metrics.staffSpace * 1.6

        for note in score.notes where note.pitch != nil && indexSet.contains(note.measureIndex) {
            // Outgoing tie start on this system
            if note.tieStart {
                guard let from = notePositions[note.id] else { continue }
                let candidates = score.notes.filter {
                    $0.id > note.id
                        && $0.tieStop
                        && $0.staff == note.staff
                        && $0.voice == note.voice
                        && $0.pitch?.midiNumber == note.pitch?.midiNumber
                }
                guard let next = candidates.first else { continue }
                let upward = !(noteStemUp[note.id] ?? true)
                let hi = highlightedIDs.contains(note.id) || highlightedIDs.contains(next.id)

                if let to = notePositions[next.id] {
                    commands.append(.tie(from: from, to: to, upward: upward, highlighted: hi))
                } else if !indexSet.contains(next.measureIndex) {
                    // Partner is on a later system — half-tie to the right barline.
                    let to = CGPoint(x: systemRightX - metrics.staffSpace * 0.2, y: from.y)
                    let start = CGPoint(x: from.x + metrics.noteheadWidth * 0.5, y: from.y)
                    // Keep the half-tie short.
                    let clampedTo = CGPoint(x: min(to.x, start.x + half * 2.2), y: to.y)
                    commands.append(.tie(from: start, to: clampedTo, upward: upward, highlighted: hi))
                }
            }

            // Incoming tie stop whose start is on a previous system
            if note.tieStop {
                guard let to = notePositions[note.id] else { continue }
                let starts = score.notes.filter {
                    $0.id < note.id
                        && $0.tieStart
                        && $0.staff == note.staff
                        && $0.voice == note.voice
                        && $0.pitch?.midiNumber == note.pitch?.midiNumber
                }
                guard let prev = starts.last else { continue }
                if indexSet.contains(prev.measureIndex) { continue } // same-system handled via start
                guard notePositions[prev.id] == nil else { continue }

                let upward = !(noteStemUp[note.id] ?? true)
                let hi = highlightedIDs.contains(note.id) || highlightedIDs.contains(prev.id)
                let from = CGPoint(x: contentStartX + metrics.staffSpace * 0.15, y: to.y)
                let end = CGPoint(x: to.x, y: to.y)
                let clampedFrom = CGPoint(x: max(from.x, end.x - half * 2.2), y: from.y)
                commands.append(.tie(from: clampedFrom, to: end, upward: upward, highlighted: hi))
            }
        }
    }

    // MARK: - Pitch → staff Y

    nonisolated private static func diatonicIndex(_ pitch: Pitch) -> Int {
        pitch.octave * 7 + pitch.step.letterIndex
    }

    /// Bottom staff line diatonic index for a clef.
    nonisolated private static func bottomLineDiatonic(clef: Clef) -> Int {
        if clef.sign.uppercased() == "F" {
            // Bass: bottom line G2
            return 2 * 7 + PitchStep.g.letterIndex
        }
        // Treble: bottom line E4
        return 4 * 7 + PitchStep.e.letterIndex
    }

    /// Staff Y for a half-space position. Position 0 = bottom line; each step = ½ staff space upward.
    nonisolated static func staffY(
        position: Int,
        staffOriginY: CGFloat,
        metrics: ScoreLayoutMetrics
    ) -> CGFloat {
        staffOriginY + metrics.staffHeight - CGFloat(position) * (metrics.staffSpace * 0.5)
    }

    nonisolated static func staffY(
        pitch: Pitch,
        clef: Clef,
        staffOriginY: CGFloat,
        metrics: ScoreLayoutMetrics
    ) -> CGFloat {
        let position = diatonicIndex(pitch) - bottomLineDiatonic(clef: clef)
        return staffY(position: position, staffOriginY: staffOriginY, metrics: metrics)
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
