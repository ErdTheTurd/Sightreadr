import CoreText
import SwiftUI

/// Scrollable Canvas engraving of a `Score`, with highlight bands and auto-scroll.
struct ScoreView: View {
    let score: Score
    var highlightedIDs: Set<Int> = []

    @State private var laidOut: LaidOutScore?
    @State private var canvasWidth: CGFloat = 400

    var body: some View {
        GeometryReader { geo in
            let width = max(320, geo.size.width)
            ScrollViewReader { proxy in
                ScrollView {
                    ZStack(alignment: .topLeading) {
                        paperChrome(width: width)

                        if let laidOut {
                            let titleOffset = titleBlockHeight
                            ForEach(laidOut.systems, id: \.index) { system in
                                Color.clear
                                    .frame(width: 1, height: max(system.frame.height, 1))
                                    .id("system-\(system.index)")
                                    .offset(
                                        x: 24,
                                        y: 10 + titleOffset + system.frame.minY
                                    )
                            }
                        }
                    }
                }
                .background(Color(.systemGroupedBackground))
                .onAppear {
                    canvasWidth = width
                    relayout(width: width)
                }
                .onChange(of: width) { _, w in
                    canvasWidth = w
                    relayout(width: w)
                }
                .onChange(of: score) { _, _ in
                    relayout(width: canvasWidth)
                }
                .onChange(of: highlightedIDs) { _, ids in
                    relayout(width: canvasWidth)
                    guard !ids.isEmpty, let laidOut else { return }
                    if let system = laidOut.systems.first(where: { !$0.noteIDs.isDisjoint(with: ids) }) {
                        withAnimation(.easeInOut(duration: 0.28)) {
                            proxy.scrollTo("system-\(system.index)", anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var titleBlockHeight: CGFloat {
        score.composer.isEmpty ? 52 : 68
    }

    @ViewBuilder
    private func paperChrome(width: CGFloat) -> some View {
        VStack(alignment: .center, spacing: 0) {
            titleBlock
                .padding(.top, 18)
                .padding(.bottom, 8)

            Canvas { context, size in
                draw(context: context, size: size)
            }
            .frame(
                width: width - 24,
                height: max(laidOut?.contentSize.height ?? 200, 160)
            )
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(SightreadTheme.paper)
                .shadow(color: SightreadTheme.paperShadow, radius: 8, y: 2)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var titleBlock: some View {
        VStack(spacing: 4) {
            Text(score.title.isEmpty ? "Untitled" : score.title)
                .font(.system(.title2, design: .serif).weight(.semibold))
                .foregroundStyle(SightreadTheme.ink)
                .multilineTextAlignment(.center)
            if !score.composer.isEmpty {
                Text(score.composer)
                    .font(.system(.subheadline, design: .serif))
                    .foregroundStyle(SightreadTheme.ink.opacity(0.65))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20)
    }

    private func relayout(width: CGFloat) {
        var metrics = ScoreLayoutMetrics()
        metrics.titleBlockHeight = 0
        metrics.topMargin = 12
        laidOut = ScoreLayout.layout(
            score: score,
            width: max(280, width - 48),
            highlightedIDs: highlightedIDs,
            metrics: metrics
        )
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
