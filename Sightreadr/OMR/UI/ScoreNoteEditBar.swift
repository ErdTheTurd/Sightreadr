import SwiftUI

/// Compact text-labelled edit controls for the selected note on the fix screen.
struct ScoreNoteEditBar: View {
    @Bindable var model: ScoreEditModel

    var body: some View {
        Group {
            if let note = model.selectedNote {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        if note.pitch != nil {
                            pitchControls
                            accidentalControls(for: note)
                        } else {
                            makeNoteButton
                        }
                        durationControls(for: note)
                        actionControls
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        }
        .background(Color(.secondarySystemBackground))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.black.opacity(0.06))
                .frame(height: 1)
        }
    }

    // MARK: - Pitch

    private var pitchControls: some View {
        HStack(spacing: 4) {
            editButton("Down") {
                model.stepPitch(by: -1)
            }
            .accessibilityLabel("Step pitch down")

            editButton("Up") {
                model.stepPitch(by: 1)
            }
            .accessibilityLabel("Step pitch up")
        }
    }

    private func accidentalControls(for note: NoteEvent) -> some View {
        HStack(spacing: 2) {
            accidentalSegment(label: "None", character: nil, selected: note.writtenAccidental == nil) {
                model.setWrittenAccidental(nil)
            }
            accidentalSegment(
                label: "Sharp",
                character: SMuFL.accidentalSharp,
                selected: note.writtenAccidental == .sharp
            ) {
                model.setWrittenAccidental(.sharp)
            }
            accidentalSegment(
                label: "Flat",
                character: SMuFL.accidentalFlat,
                selected: note.writtenAccidental == .flat
            ) {
                model.setWrittenAccidental(.flat)
            }
            accidentalSegment(
                label: "Natural",
                character: SMuFL.accidentalNatural,
                selected: note.writtenAccidental == .natural
            ) {
                model.setWrittenAccidental(.natural)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(SightreadTheme.paper.opacity(0.9))
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Accidental")
    }

    private func accidentalSegment(
        label: String,
        character: Character?,
        selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if let character {
                    BravuraGlyphView(character: character, size: 20)
                        .frame(width: 28, height: 28)
                } else {
                    Text("None")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(selected ? SightreadTheme.accent : SightreadTheme.ink)
                        .frame(minWidth: 36, minHeight: 28)
                }
            }
            .padding(.horizontal, 4)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(selected ? SightreadTheme.accentWash : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: - Duration

    private func durationControls(for note: NoteEvent) -> some View {
        HStack(spacing: 2) {
            ForEach(NoteType.allCases, id: \.self) { type in
                let selected = note.type == type
                Button {
                    model.setDuration(type: type)
                } label: {
                    BravuraGlyphView(character: SMuFL.durationNote(for: type), size: 22)
                        .frame(width: 30, height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(selected ? SightreadTheme.accentWash : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(type.accessibilityName) note")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }

            Button {
                model.setDotted(note.dots == 0)
            } label: {
                Text("Dot")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(note.dots > 0 ? SightreadTheme.accent : SightreadTheme.ink)
                    .padding(.horizontal, 8)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(note.dots > 0 ? SightreadTheme.accentWash : Color.clear)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Augmentation dot")
            .accessibilityAddTraits(note.dots > 0 ? .isSelected : [])
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(SightreadTheme.paper.opacity(0.9))
        )
    }

    // MARK: - Actions

    private var actionControls: some View {
        HStack(spacing: 6) {
            editButton("Delete") {
                model.deleteSelected()
            }
            .accessibilityLabel("Delete note")

            editButton("Insert") {
                model.insertAfterSelected()
            }
            .accessibilityLabel("Insert note after selection")
        }
    }

    private var makeNoteButton: some View {
        editButton("Make note") {
            model.makeNoteFromRest()
        }
        .accessibilityLabel("Make note from rest")
    }

    private func editButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(SightreadTheme.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.10), lineWidth: 1)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(SightreadTheme.paper)
                        )
                )
        }
        .buttonStyle(.plain)
    }
}

/// Renders a single Bravura / SMuFL glyph for compact UI labels.
struct BravuraGlyphView: View {
    let character: Character
    var size: CGFloat = 22
    var color: Color = SightreadTheme.ink

    var body: some View {
        Canvas { context, canvasSize in
            let point = CGPoint(x: canvasSize.width * 0.15, y: canvasSize.height * 0.72)
            if let path = BravuraGlyph.path(for: character, size: size, at: point) {
                context.fill(path, with: .color(color))
            }
        }
        .frame(width: size * 1.15, height: size * 1.25)
        .accessibilityHidden(true)
    }
}
