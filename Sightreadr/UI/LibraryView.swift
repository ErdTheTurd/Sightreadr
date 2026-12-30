import SwiftUI

/// Calm list of bundled sample scores plus an entry to captured sessions.
struct LibraryView: View {
    let library: ScoreLibrary
    var onSelectScore: (ScoreLibraryItem) -> Void
    var onOpenCapture: () -> Void

    var body: some View {
        List {
            Section {
                ForEach(library.items) { item in
                    Button {
                        onSelectScore(item)
                    } label: {
                        scoreRow(item)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                Text("Sample scores")
            }

            Section {
                Button {
                    onOpenCapture()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "doc.viewfinder")
                            .font(.body.weight(.medium))
                            .foregroundStyle(SightreadTheme.accent)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Captured sessions")
                                .font(.body.weight(.medium))
                                .foregroundStyle(.primary)
                            Text("Scan or import pages")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Sightreadr")
        .navigationBarTitleDisplayMode(.large)
        .onAppear {
            print("[Sightread] screen=library")
        }
    }

    @ViewBuilder
    private func scoreRow(_ item: ScoreLibraryItem) -> some View {
        let summary = scoreSummary(for: item)
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.system(.body, design: .serif).weight(.semibold))
                    .foregroundStyle(.primary)
                Text(item.subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let summary {
                    Text(summary)
                        .font(.caption)
                        .foregroundStyle(SightreadTheme.accent)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private func scoreSummary(for item: ScoreLibraryItem) -> String? {
        guard let score = try? library.score(for: item),
              let measure = score.measures.first
        else { return nil }
        let key = SightreadTheme.keyName(
            fifths: measure.attributes.key.fifths,
            mode: measure.attributes.key.mode
        )
        let time = "\(measure.attributes.time.beats)/\(measure.attributes.time.beatType)"
        return "\(key) · \(time)"
    }
}
