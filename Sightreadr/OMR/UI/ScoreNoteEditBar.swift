import SwiftUI

/// Compact text-labelled edit controls for the selected note on the fix screen.
struct ScoreNoteEditBar: View {
    @Bindable var model: ScoreEditModel
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        if let note = model.selectedNote {
            Group {
                if sizeClass == .compact {
                    compactRows(for: note)
                } else {
                    regularRow(for: note)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity)
            .background {
                Color(.secondarySystemBackground)
                    .ignoresSafeArea(edges: .bottom)
            }
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(Color.black.opacity(0.06))
                    .frame(height: 1)
            }
            .safeAreaPadding(.bottom)
        }
    }

    // MARK: - Layouts

    /// Compact: two calm rows that fit within the safe area (no horizontal scrolling).
    private func compactRows(for note: NoteEvent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if note.pitch != nil {
                    pitchControls
                    accidentalControls(for: note)
                } else {
                    makeNoteButton
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                durationControls(for: note, compact: true)
                Spacer(minLength: 0)
                actionControls
            }
        }
    }

    /// Regular width: a single row is fine.
    private func regularRow(for note: NoteEvent) -> some View {
        HStack(spacing: 10) {
            if note.pitch != nil {
                pitchControls
                accidentalControls(for: note)
            } else {
                makeNoteButton
            }
            durationControls(for: note, compact: false)
            Spacer(minLength: 0)
            actionControls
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
                    BravuraGlyphView(character: character, size: 18)
                        .frame(width: 26, height: 26)
                } else {
                    Text("None")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(selected ? SightreadTheme.accent : SightreadTheme.ink)
                        .frame(minWidth: 32, minHeight: 26)
                }
            }
            .padding(.horizontal, 3)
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

    private func durationControls(for note: NoteEvent, compact: Bool) -> some View {
        let glyphSize: CGFloat = compact ? 18 : 22
        let cell: CGFloat = compact ? 26 : 30

        return HStack(spacing: 1) {
            ForEach(NoteType.allCases, id: \.self) { type in
                let selected = note.type == type
                Button {
                    model.setDuration(type: type)
                } label: {
                    BravuraGlyphView(character: SMuFL.durationNote(for: type), size: glyphSize)
                        .frame(width: cell, height: cell + 2)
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
                    .padding(.horizontal, compact ? 6 : 8)
                    .frame(height: cell + 2)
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
