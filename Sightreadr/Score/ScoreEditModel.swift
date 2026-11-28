import Foundation
import Observation

/// Snapshot-based undo/redo editor for a recognized score on the fix screen.
@MainActor
@Observable
final class ScoreEditModel {
    private struct Snapshot: Sendable {
        var score: Score
        var selectedEventIndex: Int?
    }

    private(set) var score: Score
    var selectedEventIndex: Int?
    var titleText: String

    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    private let undoCap = 100
    private var isPerformingUndoRedo = false

    /// Weak reference to the environment undo manager for shake / three-finger gestures.
    var undoManager: UndoManager?

    /// Optional pitch preview callback fired after user edits that change pitch or insert a note.
    var onPreviewPitch: ((Pitch) -> Void)?

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var selectedNote: NoteEvent? {
        guard let selectedEventIndex, score.notes.indices.contains(selectedEventIndex) else {
            return nil
        }
        return score.notes[selectedEventIndex]
    }

    var selectedIDs: Set<Int> {
        guard let note = selectedNote else { return [] }
        return [note.id]
    }

    /// Measure indices whose content duration does not match the time signature.
    var irregularMeasureIndices: Set<Int> {
        var result = Set<Int>()
        for measure in score.measures {
            if !measureMatchesTimeSignature(measureIndex: measure.index) {
                result.insert(measure.index)
            }
        }
        return result
    }

    init(score: Score) {
        var initial = score
        let title = score.title.isEmpty || score.title == "OMR" ? "Scanned score" : score.title
        initial.title = title
        self.score = initial
        self.titleText = title
        self.selectedEventIndex = nil
    }

    // MARK: - Selection

    func select(eventIndex: Int?) {
        if let eventIndex, score.notes.indices.contains(eventIndex) {
            selectedEventIndex = eventIndex
        } else {
            selectedEventIndex = nil
        }
    }

    // MARK: - Undo / Redo

    func undo() {
        guard !isPerformingUndoRedo else { return }
        guard let previous = undoStack.popLast() else { return }
        isPerformingUndoRedo = true
        defer { isPerformingUndoRedo = false }

        redoStack.append(Snapshot(score: score, selectedEventIndex: selectedEventIndex))
        score = previous.score
        titleText = previous.score.title
        selectedEventIndex = previous.selectedEventIndex
        clampSelection()
        // Only while UndoManager is undoing — registration becomes the redo for gestures.
        if undoManager?.isUndoing == true {
            undoManager?.registerUndo(withTarget: self) { $0.redo() }
        }
    }

    func redo() {
        guard !isPerformingUndoRedo else { return }
        guard let next = redoStack.popLast() else { return }
        isPerformingUndoRedo = true
        defer { isPerformingUndoRedo = false }

        undoStack.append(Snapshot(score: score, selectedEventIndex: selectedEventIndex))
        if undoStack.count > undoCap {
            undoStack.removeFirst(undoStack.count - undoCap)
        }
        score = next.score
        titleText = next.score.title
        selectedEventIndex = next.selectedEventIndex
        clampSelection()
        if undoManager?.isRedoing == true {
            undoManager?.registerUndo(withTarget: self) { $0.undo() }
        }
    }

    // MARK: - Edits

    func stepPitch(by delta: Int) {
        guard let index = selectedEventIndex,
              score.notes.indices.contains(index),
              var pitch = score.notes[index].pitch else { return }
        let note = score.notes[index]
        let measure = score.measures[safe: note.measureIndex]
        let keyFifths = measure?.attributes.key.fifths ?? 0

        let letter = pitch.step.letterIndex + delta
        var octave = pitch.octave
        var stepIndex = letter
        while stepIndex < 0 {
            stepIndex += 7
            octave -= 1
        }
        while stepIndex > 6 {
            stepIndex -= 7
            octave += 1
        }
        let step = PitchStep.from(letterIndex: stepIndex)
        let keyAlter = Self.keyAlter(for: step, fifths: keyFifths)
        // Changing step clears an explicit accidental; sounding pitch follows the key.
        pitch = Pitch(step: step, alter: keyAlter, octave: octave)

        commit(preview: true) { score in
            score.notes[index].pitch = pitch
            score.notes[index].writtenAccidental = nil
        }
    }

    func setWrittenAccidental(_ accidental: WrittenAccidental?) {
        guard let index = selectedEventIndex,
              score.notes.indices.contains(index),
              var pitch = score.notes[index].pitch else { return }
        let note = score.notes[index]
        let measure = score.measures[safe: note.measureIndex]
        let keyFifths = measure?.attributes.key.fifths ?? 0

        if let accidental {
            pitch.alter = accidental.alter
        } else {
            pitch.alter = Self.keyAlter(for: pitch.step, fifths: keyFifths)
        }

        commit(preview: true) { score in
            score.notes[index].pitch = pitch
            score.notes[index].writtenAccidental = accidental
        }
    }

    func setDuration(type: NoteType) {
        guard let index = selectedEventIndex, score.notes.indices.contains(index) else { return }
        let dots = score.notes[index].dots
        commit(preview: false) { score in
            score.notes[index].type = type
            score.notes[index].durationBeats = type.durationBeats(dots: dots)
            Self.recomputeOnsets(in: &score, around: index)
        }
    }

    func setDotted(_ dotted: Bool) {
        guard let index = selectedEventIndex, score.notes.indices.contains(index) else { return }
        let type = score.notes[index].type
        let dots = dotted ? 1 : 0
        commit(preview: false) { score in
            score.notes[index].dots = dots
            score.notes[index].durationBeats = type.durationBeats(dots: dots)
            Self.recomputeOnsets(in: &score, around: index)
        }
    }

    func deleteSelected() {
        guard let index = selectedEventIndex, score.notes.indices.contains(index) else { return }
        let staff = score.notes[index].staff
        let voice = score.notes[index].voice
        let measureIndex = score.notes[index].measureIndex
        let selectAfter: Int?
        if score.notes.indices.contains(index + 1) {
            selectAfter = index // next note shifts into `index` after removal
        } else if index > 0 {
            selectAfter = index - 1
        } else {
            selectAfter = nil
        }

        commit(preview: false) { score in
            score.notes.remove(at: index)
            Self.recomputeOnsets(
                in: &score,
                measureIndex: measureIndex,
                staff: staff,
                voice: voice
            )
        }

        if let selectAfter, score.notes.indices.contains(selectAfter) {
            selectedEventIndex = selectAfter
        } else {
            selectedEventIndex = nil
        }
    }

    func insertAfterSelected() {
        guard let index = selectedEventIndex, score.notes.indices.contains(index) else { return }
        let selected = score.notes[index]
        let pitch: Pitch
        if let existing = selected.pitch {
            pitch = existing
        } else {
            pitch = Self.middleLinePitch(for: selected, in: score)
        }
        let insertIndex = index + 1
        let newID = (score.notes.map(\.id).max() ?? 0) + 1
        let newNote = NoteEvent(
            id: newID,
            staff: selected.staff,
            voice: selected.voice,
            pitch: pitch,
            type: .quarter,
            dots: 0,
            tieStart: false,
            tieStop: false,
            isChord: false,
            onsetBeats: selected.onsetBeats + selected.durationBeats,
            durationBeats: NoteType.quarter.durationBeats(dots: 0),
            measureIndex: selected.measureIndex,
            writtenAccidental: nil
        )

        pushUndoSnapshot()
        score.notes.insert(newNote, at: insertIndex)
        Self.recomputeOnsets(in: &score, around: insertIndex)
        selectedEventIndex = insertIndex
        onPreviewPitch?(pitch)
        registerWithUndoManager()
    }

    func makeNoteFromRest() {
        guard let index = selectedEventIndex,
              score.notes.indices.contains(index),
              score.notes[index].pitch == nil else { return }
        let note = score.notes[index]
        let pitch = Self.middleLinePitch(for: note, in: score)
        commit(preview: true) { score in
            score.notes[index].pitch = pitch
            score.notes[index].writtenAccidental = nil
            score.notes[index].tieStart = false
            score.notes[index].tieStop = false
        }
    }

    // MARK: - Internals

    private func commit(preview: Bool, mutate: (inout Score) -> Void) {
        pushUndoSnapshot()
        mutate(&score)
        clampSelection()
        if preview, let pitch = selectedNote?.pitch {
            onPreviewPitch?(pitch)
        }
        registerWithUndoManager()
    }

    private func pushUndoSnapshot() {
        undoStack.append(Snapshot(score: score, selectedEventIndex: selectedEventIndex))
        if undoStack.count > undoCap {
            undoStack.removeFirst(undoStack.count - undoCap)
        }
        redoStack.removeAll()
    }

    private func registerWithUndoManager() {
        undoManager?.registerUndo(withTarget: self) { target in
            target.undo()
        }
        undoManager?.setActionName("Edit Score")
    }

    private func clampSelection() {
        if let selectedEventIndex, !score.notes.indices.contains(selectedEventIndex) {
            self.selectedEventIndex = score.notes.isEmpty ? nil : score.notes.count - 1
        }
    }

    private func measureMatchesTimeSignature(measureIndex: Int) -> Bool {
        guard score.measures.indices.contains(measureIndex) else { return true }
        let measure = score.measures[measureIndex]
        let expected = measure.attributes.time.measureLengthBeats
        // Group by staff + voice; each stream should fill the measure.
        let groups = Dictionary(grouping: score.notes.filter {
            $0.measureIndex == measureIndex && !$0.isChord
        }) { "\($0.staff)-\($0.voice)" }

        if groups.isEmpty {
            return abs(expected) < 1e-6
        }
        for (_, events) in groups {
            let total = events.reduce(0.0) { $0 + $1.durationBeats }
            if abs(total - expected) > 0.001 {
                return false
            }
        }
        return true
    }

    /// Recompute absolute onsets for events following an edit in the same measure/part/voice.
    static func recomputeOnsets(in score: inout Score, around eventIndex: Int) {
        guard score.notes.indices.contains(eventIndex) else { return }
        let note = score.notes[eventIndex]
        recomputeOnsets(
            in: &score,
            measureIndex: note.measureIndex,
            staff: note.staff,
            voice: note.voice
        )
    }

    static func recomputeOnsets(
        in score: inout Score,
        measureIndex: Int,
        staff: Int,
        voice: Int
    ) {
        guard score.measures.indices.contains(measureIndex) else { return }
        let start = score.measures[measureIndex].startBeat
        let indices = score.notes.indices.filter {
            let n = score.notes[$0]
            return n.measureIndex == measureIndex && n.staff == staff && n.voice == voice
        }
        guard !indices.isEmpty else { return }

        var cursor = start
        var lastNonChordOnset = start
        for i in indices {
            if score.notes[i].isChord {
                score.notes[i].onsetBeats = lastNonChordOnset
            } else {
                score.notes[i].onsetBeats = cursor
                lastNonChordOnset = cursor
                cursor += score.notes[i].durationBeats
            }
        }
        // Measure length stays tied to the time signature; over/under-full bars are allowed
        // and surfaced as quiet markers in the layout — never block editing.
    }

    static func keyAlter(for step: PitchStep, fifths: Int) -> Int {
        if fifths > 0 {
            let order: [PitchStep] = [.f, .c, .g, .d, .a, .e, .b]
            let count = min(7, fifths)
            if order.prefix(count).contains(step) { return 1 }
        } else if fifths < 0 {
            let order: [PitchStep] = [.b, .e, .a, .d, .g, .c, .f]
            let count = min(7, -fifths)
            if order.prefix(count).contains(step) { return -1 }
        }
        return 0
    }

    static func middleLinePitch(for note: NoteEvent, in score: Score) -> Pitch {
        let measure = score.measures[safe: note.measureIndex]
        let clef = measure?.attributes.clefs[note.staff]
            ?? (note.staff == 2 ? Clef(sign: "F", line: 4, staff: 2) : Clef())
        let fifths = measure?.attributes.key.fifths ?? 0
        let step: PitchStep
        let octave: Int
        if clef.sign.uppercased() == "F" {
            step = .d
            octave = 3
        } else {
            step = .b
            octave = 4
        }
        return Pitch(step: step, alter: keyAlter(for: step, fifths: fifths), octave: octave)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
