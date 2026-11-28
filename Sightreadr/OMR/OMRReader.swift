import CoreGraphics
import Foundation
import os

/// Progress while running the page → systems → symbols pipeline.
nonisolated struct OMRProgress: Sendable {
    enum Stage: Sendable {
        /// Deskew / staff detect / straighten for page `pageIndex` of `pageCount` (0-based index).
        case straighteningPage(pageIndex: Int, pageCount: Int)
        /// Encoder/decoder for system `systemIndex` of `systemCount` (0-based).
        case readingSystem(systemIndex: Int, systemCount: Int)
    }

    var stage: Stage
}

/// Timing for one input page.
nonisolated struct OMRPageTiming: Sendable {
    var pageIndex: Int
    var seconds: Double
    var systemCount: Int
    var staffCount: Int
    var angleDegrees: Double
}

/// Result of a multi-page OMR read.
nonisolated struct OMRResult: Sendable {
    var score: Score
    /// Flat recognized events: (onsetQuarters, staff, midi, durationQuarters).
    var events: [(onsetQuarters: Double, staff: Int, midi: Int?, durationQuarters: Double)]
    var pageTimings: [OMRPageTiming]
    var systemCount: Int
}

/// Background OMR pipeline: pages → deskew → staves → systems → canvases → symbols → Score.
///
/// Heavy work runs off the main actor via `Task.detached`. Construct with model URLs once downloaded.
nonisolated final class OMRReader: @unchecked Sendable {
    private let vocabulary: OMRVocabulary
    private let encoderURL: URL
    private let decoderURL: URL

    init(vocabulary: OMRVocabulary, encoderURL: URL, decoderURL: URL) {
        self.vocabulary = vocabulary
        self.encoderURL = encoderURL
        self.decoderURL = decoderURL
    }

    /// Reads one or more page images into a single concatenated `Score`.
    ///
    /// Heavy work runs off the main actor. Cancelling the calling task cancels the work.
    func read(
        pages: [CGImage],
        progress: @escaping @Sendable (OMRProgress) -> Void
    ) async throws -> OMRResult {
        let vocabulary = self.vocabulary
        let encoderURL = self.encoderURL
        let decoderURL = self.decoderURL
        let work = Task.detached(priority: .userInitiated) {
            try Self.run(
                pages: pages,
                vocabulary: vocabulary,
                encoderURL: encoderURL,
                decoderURL: decoderURL,
                progress: progress
            )
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private static func run(
        pages: [CGImage],
        vocabulary: OMRVocabulary,
        encoderURL: URL,
        decoderURL: URL,
        progress: @escaping @Sendable (OMRProgress) -> Void
    ) throws -> OMRResult {
        guard !pages.isEmpty else {
            throw OMRError.reader("No pages to read")
        }

        let logger = Logger(subsystem: "com.sightread.app", category: "omr")
        let staffReader = StaffReader(
            vocabulary: vocabulary,
            encoderURL: encoderURL,
            decoderURL: decoderURL
        )

        var allSystems: [SymbolsToScore.SystemSymbols] = []
        var pageTimings: [OMRPageTiming] = []
        let pageCount = pages.count

        for (pageIndex, cgImage) in pages.enumerated() {
            try Task.checkCancellation()
            progress(OMRProgress(stage: .straighteningPage(pageIndex: pageIndex, pageCount: pageCount)))
            let pageStart = CFAbsoluteTimeGetCurrent()

            var gray = GrayImage.fromCGImage(cgImage)
            gray = gray.downscaled(maxLongSide: 2400)

            // deskew
            let (deskewed, angle) = StaffDetector.deskew(gray)

            // find_staves + group_systems
            let (staves, ink) = StaffDetector.findStaves(deskewed)
            let systems = StaffDetector.groupSystems(
                staves: staves,
                ink: ink,
                width: deskewed.width,
                height: deskewed.height
            )

            let systemCount = systems.count
            for (k, sysm) in systems.enumerated() {
                try Task.checkCancellation()
                progress(
                    OMRProgress(stage: .readingSystem(systemIndex: k, systemCount: max(systemCount, 1)))
                )

                let prev: DetectedStaff? = k > 0 ? systems[k - 1].last : nil
                let nxt: DetectedStaff? = (k + 1 < systems.count) ? systems[k + 1].first : nil
                let first = sysm[0]
                let last = sysm[sysm.count - 1]

                let yAbove: (Double) -> Double = { x in
                    if let prev {
                        return (StaffDetector.centerY(prev, x: x) + StaffDetector.centerY(first, x: x)) / 2
                    }
                    return 0
                }
                let yBelow: (Double) -> Double = { x in
                    if let nxt {
                        return (StaffDetector.centerY(last, x: x) + StaffDetector.centerY(nxt, x: x)) / 2
                    }
                    return Double(deskewed.height)
                }

                // straighten_crop → to_canvas
                let crop = StaffDetector.straightenCrop(
                    deskewed,
                    system: sysm,
                    yAbove: yAbove,
                    yBelow: yBelow
                )
                let canvas = StaffDetector.toCanvas(crop)

                var symbols = try staffReader.predict(canvas: canvas)
                // Single staff: keep only upper / "." / empty (is_upper_or_has_no_position).
                if sysm.count == 1 {
                    symbols = StaffReader.filterSingleStaff(symbols)
                }

                allSystems.append(
                    SymbolsToScore.SystemSymbols(staffCount: sysm.count, symbols: symbols)
                )
            }

            let elapsed = CFAbsoluteTimeGetCurrent() - pageStart
            pageTimings.append(
                OMRPageTiming(
                    pageIndex: pageIndex,
                    seconds: elapsed,
                    systemCount: systemCount,
                    staffCount: staves.count,
                    angleDegrees: angle
                )
            )
        }

        let omrEvents = SymbolsToScore.events(from: allSystems)
        let score = SymbolsToScore.score(from: allSystems, title: "OMR", tempoBPM: 120)
        let flat: [(onsetQuarters: Double, staff: Int, midi: Int?, durationQuarters: Double)] =
            omrEvents.map { ($0.onsetQuarters, $0.staff, $0.midi, $0.durationQuarters) }

        let totalSeconds = pageTimings.reduce(0.0) { $0 + $1.seconds }
        let noteCount = omrEvents.filter { $0.midi != nil }.count
        logger.info(
            "OMR pages=\(pageCount) systems=\(allSystems.count) notes=\(noteCount) seconds=\(String(format: "%.2f", totalSeconds))"
        )

        #if DEBUG
        dumpEventsJSON(flat)
        #endif

        return OMRResult(
            score: score,
            events: flat,
            pageTimings: pageTimings,
            systemCount: allSystems.count
        )
    }

    #if DEBUG
    private static func dumpEventsJSON(
        _ events: [(onsetQuarters: Double, staff: Int, midi: Int?, durationQuarters: Double)]
    ) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let dir = docs.appendingPathComponent("omr-results", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let rows: [[String: Any]] = events.map { e in
            var row: [String: Any] = [
                "onset": e.onsetQuarters,
                "staff": e.staff,
                "dur": e.durationQuarters,
            ]
            if let midi = e.midi {
                row["midi"] = midi
            } else {
                row["midi"] = NSNull()
            }
            return row
        }
        guard JSONSerialization.isValidJSONObject(rows),
              let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted])
        else { return }
        try? data.write(to: dir.appendingPathComponent("latest.json"), options: .atomic)
    }
    #endif
}
