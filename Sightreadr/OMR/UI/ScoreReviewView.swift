import SwiftUI

/// Lightweight review of a recognized score before playback.
/// Full fix-up UI comes later; for now: title, paper score, and Play.
struct ScoreReviewView: View {
    @Environment(PlaybackEngine.self) private var engine

    private let score: Score
    @State private var titleText: String

    init(score: Score) {
        self.score = score
        let initialTitle = score.title.isEmpty || score.title == "OMR" ? "Scanned score" : score.title
        _titleText = State(initialValue: initialTitle)
    }

    var body: some View {
        VStack(spacing: 0) {
            titleField
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(.secondarySystemBackground))

            ScoreView(score: displayScore, highlightedIDs: [])
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Review")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                NavigationLink {
                    ScoreScreen(score: displayScore, engine: engine)
                } label: {
                    Text("Play")
                        .font(.body.weight(.semibold))
                }
                .tint(SightreadTheme.accent)
            }
        }
        .onAppear {
            print("[Sightread] screen=score-review")
        }
    }

    private var displayScore: Score {
        var copy = score
        let trimmed = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.title = trimmed.isEmpty ? "Scanned score" : trimmed
        return copy
    }

    private var titleField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Title")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            TextField("Scanned score", text: $titleText)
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
        }
    }
}
