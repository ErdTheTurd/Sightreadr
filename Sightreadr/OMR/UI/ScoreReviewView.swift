import SwiftUI

/// Fix screen for a recognized score: select notes, edit pitch/duration, then Play.
struct ScoreReviewView: View {
    @Environment(PlaybackEngine.self) private var engine
    @Environment(\.undoManager) private var undoManager

    @State private var model: ScoreEditModel
    @State private var didRunFixDemo = false
    @State private var didBindPreview = false
    @State private var editBarHeight: CGFloat = 0

    private let runFixDemo: Bool

    init(score: Score, runFixDemo: Bool = false) {
        _model = State(initialValue: ScoreEditModel(score: score))
        self.runFixDemo = runFixDemo
    }

    var body: some View {
        @Bindable var model = model
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                titleField(model: model)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color(.secondarySystemBackground))

                ScoreView(
                    score: displayScore,
                    highlightedIDs: [],
                    selectedIDs: model.selectedIDs,
                    irregularMeasureIndices: model.irregularMeasureIndices,
                    onSelectEventIndex: { index in
                        model.select(eventIndex: index)
                    },
                    bottomContentInset: model.selectedNote != nil ? editBarHeight : 0
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if model.selectedNote != nil {
                ScoreNoteEditBar(model: model)
                    .background {
                        GeometryReader { geo in
                            Color.clear.preference(
                                key: EditBarHeightKey.self,
                                value: geo.size.height
                            )
                        }
                    }
            }
        }
        .onPreferenceChange(EditBarHeightKey.self) { height in
            editBarHeight = height
        }
        .onChange(of: model.selectedNote?.id) { _, newID in
            if newID == nil { editBarHeight = 0 }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Fix")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                Button("Undo") {
                    if let undoManager, undoManager.canUndo {
                        undoManager.undo()
                    } else {
                        model.undo()
                    }
                }
                .disabled(!model.canUndo)
                .accessibilityLabel("Undo")

                Button("Redo") {
                    if let undoManager, undoManager.canRedo {
                        undoManager.redo()
                    } else {
                        model.redo()
                    }
                }
                .disabled(!model.canRedo)
                .accessibilityLabel("Redo")
            }

            ToolbarItem(placement: .confirmationAction) {
                NavigationLink {
                    ScoreScreen(score: displayScore, engine: engine)
                } label: {
                    Text("Play")
                        .font(.body.weight(.semibold))
                }
                .tint(SightreadTheme.accent)
                .accessibilityLabel("Play edited score")
            }
        }
        .onAppear {
            print("[Sightread] screen=score-review")
            model.undoManager = undoManager
            bindPreviewIfNeeded()
            scheduleFixDemoIfNeeded()
        }
    }

    /// Edited score with the live title field applied (title edits are not undoable).
    private var displayScore: Score {
        var copy = model.score
        let trimmed = model.titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.title = trimmed.isEmpty ? "Scanned score" : trimmed
        return copy
    }

    private func titleField(model: ScoreEditModel) -> some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 6) {
            Text("Title")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            TextField("Scanned score", text: $model.titleText)
                .font(.system(.body, design: .serif).weight(.semibold))
                .foregroundStyle(SightreadTheme.ink)
                .textFieldStyle(.plain)
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .background(SightreadTheme.paper)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(Color.black.opacity(0.08), lineWidth: 1)
                )
                .accessibilityLabel("Score title")
        }
    }

    private func bindPreviewIfNeeded() {
        guard !didBindPreview else { return }
        didBindPreview = true
        model.onPreviewPitch = { [engine] pitch in
            engine.previewPitch(pitch)
        }
    }

    private func scheduleFixDemoIfNeeded() {
        #if DEBUG
        guard runFixDemo, !didRunFixDemo else { return }
        didRunFixDemo = true

        let noteIndices = model.score.notes.indices.filter { model.score.notes[$0].pitch != nil }
        guard noteIndices.count >= 3 else {
            print("[Sightread] fix-demo skipped: fewer than 3 notes")
            return
        }
        let target = noteIndices[2]
        let step: TimeInterval = 0.6

        DispatchQueue.main.asyncAfter(deadline: .now() + step * 1) {
            model.select(eventIndex: target)
            print("[Sightread] fix-demo select note index=\(target)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + step * 2) {
            model.stepPitch(by: 1)
            print("[Sightread] fix-demo step up")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + step * 3) {
            model.setWrittenAccidental(.sharp)
            print("[Sightread] fix-demo sharp")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + step * 4) {
            model.setDuration(type: .half)
            print("[Sightread] fix-demo duration=half")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + step * 5) {
            if let undoManager, undoManager.canUndo {
                undoManager.undo()
            } else {
                model.undo()
            }
            print("[Sightread] fix-demo undo last")
        }
        #endif
    }
}

private enum EditBarHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
