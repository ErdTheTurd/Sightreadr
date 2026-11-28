import CoreText
import SwiftUI

/// Scrollable Canvas engraving of a `Score`, with highlight bands and optional fix-mode selection.
struct ScoreView: View {
    let score: Score
    var highlightedIDs: Set<Int> = []
    var selectedIDs: Set<Int> = []
    var irregularMeasureIndices: Set<Int> = []
    /// When set, taps select/deselect notes for the fix screen.
    var onSelectEventIndex: ((Int?) -> Void)? = nil
    /// Caps paper width on wide / split layouts; paper is centered with even margins.
    var maxPaperWidth: CGFloat = 820
    /// Extra scroll-content padding so a bottom edit bar does not cover notation.
    var bottomContentInset: CGFloat = 0

    @State private var laidOut: LaidOutScore?
    @State private var canvasWidth: CGFloat = 400

    private let outerInset: CGFloat = 16
    private let paperInnerInset: CGFloat = 12

    var body: some View {
        GeometryReader { geo in
            let available = geo.size.width
            // Size the card from the proposed width — never from laid-out content width.
            // Do not floor to a minimum that can exceed `available` (that was clipping the trailing edge).
            let paperWidth = min(maxPaperWidth, max(0, available - outerInset * 2))
            let contentWidth = max(1, paperWidth - paperInnerInset * 2)

            ScrollViewReader { proxy in
                ScrollView {
                    // Lock scroll content to the viewport width so a wide child cannot
                    // grow the content size and clip the trailing edge asymmetrically.
                    paperChrome(paperWidth: paperWidth, contentWidth: contentWidth)
                        .frame(width: available, alignment: .center)
                        .padding(.bottom, bottomContentInset)
                }
                .background(Color(.systemGroupedBackground))
                .onAppear {
                    canvasWidth = contentWidth
                    relayout(width: contentWidth)
                }
                .onChange(of: contentWidth) { _, w in
                    canvasWidth = w
                    relayout(width: w)
                }
                .onChange(of: score) { _, _ in
                    relayout(width: canvasWidth)
                }
                .onChange(of: highlightedIDs) { _, ids in
                    relayout(width: canvasWidth)
                    scrollToHighlights(ids, proxy: proxy)
                }
                .onChange(of: selectedIDs) { _, ids in
                    relayout(width: canvasWidth)
                    scrollToHighlights(ids, proxy: proxy)
                }
                .onChange(of: irregularMeasureIndices) { _, _ in
                    relayout(width: canvasWidth)
                }
                .onChange(of: bottomContentInset) { _, _ in
                    scrollToHighlights(selectedIDs, proxy: proxy)
                }
            }
        }
    }

    @ViewBuilder
    private func paperChrome(paperWidth: CGFloat, contentWidth: CGFloat) -> some View {
        VStack(alignment: .center, spacing: 0) {
            titleBlock
                .padding(.top, 18)
                .padding(.bottom, 8)

            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    draw(context: context, size: size)
                }
                .frame(
                    width: contentWidth,
                    height: max(laidOut?.contentSize.height ?? 200, 160)
                )

                if let laidOut, onSelectEventIndex != nil {
                    interactionOverlay(laidOut: laidOut, contentWidth: contentWidth)
                }

                // Scroll anchors share the canvas coordinate space.
                if let laidOut {
                    ForEach(laidOut.systems, id: \.index) { system in
                        Color.clear
                            .frame(width: 1, height: max(system.frame.height, 1))
                            .id("system-\(system.index)")
                            .offset(x: 0, y: system.frame.minY)
                    }
                }
            }
            .frame(width: contentWidth, alignment: .topLeading)
        }
        .padding(.horizontal, paperInnerInset)
        .padding(.bottom, paperInnerInset)
        .frame(width: paperWidth, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(SightreadTheme.paper)
                .shadow(color: SightreadTheme.paperShadow, radius: 8, y: 2)
        )
        .padding(.vertical, 10)
    }

    private var titleBlock: some View {
        VStack(spacing: 4) {
            Text(score.title.isEmpty ? "Untitled" : score.title)
                .font(.system(.title2, design: .serif).weight(.semibold))
                .foregroundStyle(SightreadTheme.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if !score.composer.isEmpty {
                Text(score.composer)
                    .font(.system(.subheadline, design: .serif))
                    .foregroundStyle(SightreadTheme.ink.opacity(0.65))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
    }

    /// Invisible hit targets + empty-paper tap to deselect.
    @ViewBuilder
    private func interactionOverlay(laidOut: LaidOutScore, contentWidth: CGFloat) -> some View {
        let height = max(laidOut.contentSize.height, 160)
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: contentWidth, height: height)
                .contentShape(Rectangle())
                .onTapGesture {
                    onSelectEventIndex?(nil)
                }

            ForEach(laidOut.allNoteHits) { hit in
                let note = score.notes.indices.contains(hit.eventIndex)
                    ? score.notes[hit.eventIndex]
                    : nil
                Color.clear
                    .frame(width: hit.frame.width, height: hit.frame.height)
                    .contentShape(Rectangle())
                    .position(x: hit.frame.midX, y: hit.frame.midY)
                    .accessibilityElement()
                    .accessibilityLabel(accessibilityLabel(for: note, measureIndex: hit.measureIndex))
                    .accessibilityAddTraits(selectedIDs.contains(hit.noteID) ? .isSelected : [])
                    .accessibilityAction {
                        onSelectEventIndex?(hit.eventIndex)
                    }
                    .onTapGesture {
                        onSelectEventIndex?(hit.eventIndex)
                    }
            }

            ForEach(Array(laidOut.allMeasureBands.enumerated()), id: \.offset) { _, band in
                if irregularMeasureIndices.contains(band.measureIndex) {
                    Color.clear
                        .frame(width: max(1, band.frame.width), height: 8)
                        .position(
                            x: band.frame.midX,
                            y: band.frame.maxY + laidOut.metrics.staffSpace * 0.55
                        )
                        .accessibilityLabel(measureWarningLabel(measureIndex: band.measureIndex))
                }
            }
        }
        .frame(width: contentWidth, height: height, alignment: .topLeading)
    }

    private func scrollToHighlights(_ ids: Set<Int>, proxy: ScrollViewProxy) {
        guard !ids.isEmpty, let laidOut else { return }
        if let system = laidOut.systems.first(where: { !$0.noteIDs.isDisjoint(with: ids) }) {
            withAnimation(.easeInOut(duration: 0.28)) {
                proxy.scrollTo("system-\(system.index)", anchor: .center)
            }
        }
    }

    private func relayout(width: CGFloat) {
        var metrics = ScoreLayoutMetrics()
        metrics.titleBlockHeight = 0
        metrics.topMargin = 12
        laidOut = ScoreLayout.layout(
            score: score,
            width: max(160, width),
            highlightedIDs: highlightedIDs,
            selectedIDs: selectedIDs,
            irregularMeasureIndices: irregularMeasureIndices,
            metrics: metrics
        )
    }

    private func accessibilityLabel(for note: NoteEvent?, measureIndex: Int) -> String {
        let measureNumber: Int
        if score.measures.indices.contains(measureIndex) {
            measureNumber = score.measures[measureIndex].number
        } else {
            measureNumber = measureIndex + 1
        }
        guard let note else {
            return "Note, measure \(measureNumber)"
        }
        let dotted = note.dots > 0 ? "Dotted " : ""
        let typeName = note.type.accessibilityName
        if let pitch = note.pitch {
            return "\(dotted)\(typeName.capitalized) note, \(pitch.displayName), measure \(measureNumber)"
        }
        return "\(dotted)\(typeName.capitalized) rest, measure \(measureNumber)"
    }

    private func measureWarningLabel(measureIndex: Int) -> String {
        let number: Int
        if score.measures.indices.contains(measureIndex) {
            number = score.measures[measureIndex].number
        } else {
            number = measureIndex + 1
        }
        return "Measure \(number) does not match the time signature"
    }

    private func draw(context: GraphicsContext, size: CGSize) {
        guard let laidOut else { return }
        let metrics = laidOut.metrics
        let ink = SightreadTheme.ink
        let accent = SightreadTheme.accent
        let staffLineWidth = metrics.staffSpace * 0.13
        let ledgerLineWidth = metrics.staffSpace * 0.16
        let barlineWidth = metrics.staffSpace * 0.16
        // Slightly thicker than a hairline so stems stay visible on Canvas.
        let stemWidth = max(1.5, metrics.staffSpace * 0.16)

        for system in laidOut.systems {
            for command in system.commands {
                switch command {
                case .highlightBand(let rect):
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: 3),
                        with: .color(SightreadTheme.accentWash)
                    )
                case .selectionHalo(let rect):
                    context.fill(
                        Path(ellipseIn: rect),
                        with: .color(SightreadTheme.accentWash)
                    )
                case .measureWarning(let rect):
                    var path = Path()
                    path.move(to: CGPoint(x: rect.minX, y: rect.midY))
                    path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
                    context.stroke(path, with: .color(accent.opacity(0.45)), lineWidth: 1)
                case .staffLines(let origin, let width):
                    var path = Path()
                    for i in 0..<5 {
                        let y = origin.y + CGFloat(i) * metrics.staffSpace
                        path.move(to: CGPoint(x: origin.x, y: y))
                        path.addLine(to: CGPoint(x: origin.x + width, y: y))
                    }
                    context.stroke(path, with: .color(ink.opacity(0.85)), lineWidth: staffLineWidth)
                case .ledgerLine(let midX, let y, let halfWidth):
                    var path = Path()
                    path.move(to: CGPoint(x: midX - halfWidth, y: y))
                    path.addLine(to: CGPoint(x: midX + halfWidth, y: y))
                    context.stroke(path, with: .color(ink), lineWidth: ledgerLineWidth)
                case .stem(let from, let to, let highlighted):
                    // Filled rect instead of a stroked hairline — vertical Path strokes can
                    // disappear or anti-alias away at ~1pt widths on some Canvas backends.
                    let top = min(from.y, to.y)
                    let height = max(stemWidth, abs(to.y - from.y))
                    let rect = CGRect(
                        x: from.x - stemWidth * 0.5,
                        y: top,
                        width: stemWidth,
                        height: height
                    )
                    context.fill(Path(rect), with: .color(highlighted ? accent : ink))
                case .barline(let x, let top, let bottom, _):
                    var path = Path()
                    path.move(to: CGPoint(x: x, y: top))
                    path.addLine(to: CGPoint(x: x, y: bottom))
                    context.stroke(path, with: .color(ink), lineWidth: barlineWidth)
                case .finalBarline(let x, let top, let bottom):
                    var thin = Path()
                    thin.move(to: CGPoint(x: x - metrics.staffSpace * 0.55, y: top))
                    thin.addLine(to: CGPoint(x: x - metrics.staffSpace * 0.55, y: bottom))
                    context.stroke(thin, with: .color(ink), lineWidth: barlineWidth)
                    var thick = Path()
                    thick.move(to: CGPoint(x: x, y: top))
                    thick.addLine(to: CGPoint(x: x, y: bottom))
                    context.stroke(thick, with: .color(ink), lineWidth: metrics.staffSpace * 0.35)
                case .brace(let x, let top, let bottom):
                    var path = Path()
                    path.move(to: CGPoint(x: x + 4, y: top))
                    path.addCurve(
                        to: CGPoint(x: x + 4, y: bottom),
                        control1: CGPoint(x: x - 10, y: top + (bottom - top) * 0.25),
                        control2: CGPoint(x: x - 10, y: top + (bottom - top) * 0.75)
                    )
                    context.stroke(path, with: .color(ink), lineWidth: 1.6)
                case .tie(let from, let to, let upward, let highlighted):
                    let midX = (from.x + to.x) / 2
                    let lift = metrics.staffSpace * (upward ? -1.4 : 1.4)
                    var path = Path()
                    path.move(to: CGPoint(x: from.x + metrics.staffSpace * 0.8, y: from.y))
                    path.addQuadCurve(
                        to: CGPoint(x: to.x - metrics.staffSpace * 0.2, y: to.y),
                        control: CGPoint(x: midX, y: from.y + lift)
                    )
                    context.stroke(path, with: .color(highlighted ? accent : ink), lineWidth: 1.1)
                case .glyph(let character, let point, let highlighted):
                    if let path = BravuraGlyph.path(for: character, size: metrics.glyphSize, at: point) {
                        context.fill(path, with: .color(highlighted ? accent : ink))
                    }
                }
            }
        }
        _ = size
    }
}

/// CoreText outline drawing for SMuFL / Bravura glyphs.
/// Paths are cached per (codepoint, size); each draw flips y-up → y-down and
/// places the glyph origin (baseline) at the target point.
enum BravuraGlyph {
    private struct CacheKey: Hashable {
        var codepoint: UInt32
        var sizeBits: UInt64
    }

    private static var outlineCache: [CacheKey: CGPath] = [:]
    private static var advanceCache: [CacheKey: CGFloat] = [:]
    private static var fontCache: [UInt64: CTFont] = [:]

    static func path(for character: Character, size: CGFloat, at point: CGPoint) -> Path? {
        guard let outline = outline(for: character, size: size) else { return nil }
        var transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: point.x, ty: point.y)
        guard let transformed = outline.copy(using: &transform) else { return nil }
        return Path(transformed)
    }

    static func advance(for character: Character, size: CGFloat) -> CGFloat {
        guard let scalar = character.unicodeScalars.first else {
            return size * 0.28
        }
        let key = CacheKey(codepoint: scalar.value, sizeBits: UInt64(size.bitPattern))
        if let cached = advanceCache[key] { return cached }

        let font = bravuraFont(size: size)
        var chars = Array(String(character).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        guard !chars.isEmpty,
              CTFontGetGlyphsForCharacters(font, &chars, &glyphs, chars.count) else {
            return size * 0.28
        }
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, glyphs.count)
        let width = advances.first?.width ?? size * 0.28
        advanceCache[key] = width
        return width
    }

    private static func outline(for character: Character, size: CGFloat) -> CGPath? {
        guard let scalar = character.unicodeScalars.first else { return nil }
        let key = CacheKey(codepoint: scalar.value, sizeBits: UInt64(size.bitPattern))
        if let cached = outlineCache[key] { return cached }

        let font = bravuraFont(size: size)
        var chars = Array(String(character).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        guard !chars.isEmpty,
              CTFontGetGlyphsForCharacters(font, &chars, &glyphs, chars.count),
              let glyph = glyphs.first,
              let path = CTFontCreatePathForGlyph(font, glyph, nil) else {
            return nil
        }
        outlineCache[key] = path
        return path
    }

    private static func bravuraFont(size: CGFloat) -> CTFont {
        let bits = UInt64(size.bitPattern)
        if let cached = fontCache[bits] { return cached }
        let font = CTFontCreateWithName("Bravura" as CFString, size, nil)
        fontCache[bits] = font
        return font
    }
}
