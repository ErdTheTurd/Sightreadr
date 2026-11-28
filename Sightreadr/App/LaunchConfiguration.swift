import Foundation

/// Debug launch arguments for automated simulator verification.
///
/// Recognized flags (value is the next argv token, or a UserDefaults key of the same name):
/// - `-SRScore <id>` — open a library score
/// - `-SRAutoplay YES` — start playback after load
/// - `-SRDemoChanges YES` — scripted tempo / transpose / instrument changes
/// - `-SRTranspose <n>` / `-SRTempo <bpm>` / `-SRInstrument <name>` — initial overrides
/// - `-SRCapture YES` — open the capture screen
/// - `-SRImportLatest <n>` — import the n newest Photos assets into capture
///
/// DEBUG only:
/// - `-SROMRAutoDownload YES` — when capture appears and models are not ready,
///   present `ModelDownloadView` and start the download immediately.
/// - `-SROMRAutoRead YES` — after `-SRImportLatest` finishes importing, automatically
///   start “Read score” (downloading first if needed; with `-SROMRAutoDownload` that
///   needs no taps) and push the review screen when done.
/// - `-SRReview <fixture-name>` — open the fix / review screen with a library fixture
///   (e.g. `ode-to-joy`, `c-major-scale`, `little-minuet`) without running OMR.
/// - `-SRFixDemo YES` — when the review / fix screen appears, select the 3rd note,
///   step it up once, set it to sharp, change its duration to half, then undo the
///   last change (~0.6 s between steps), leaving the selection and edit bar visible
///   for screenshot verification. Use with `-SRReview` (or after OMR reaches review).
struct LaunchConfiguration: Sendable {
    var scoreID: String?
    var autoplay: Bool
    var demoChanges: Bool
    var transpose: Int?
    var tempo: Double?
    var instrumentName: String?
    var openCapture: Bool
    var importLatest: Int?
    /// DEBUG: auto-present model download and start it on capture appear.
    var omrAutoDownload: Bool
    /// DEBUG: after import-latest, automatically run Read score → review.
    var omrAutoRead: Bool
    /// DEBUG: open fix / review with this library fixture id / resource name.
    var reviewFixture: String?
    /// DEBUG: scripted fix-screen edits for screenshot verification.
    var fixDemo: Bool

    static func current(
        defaults: UserDefaults = .standard,
        processInfo: ProcessInfo = .processInfo
    ) -> LaunchConfiguration {
        let args = processInfo.arguments

        func hasFlag(_ name: String) -> Bool {
            args.contains("-\(name)")
        }

        func string(_ name: String) -> String? {
            if let value = argumentValue(name, in: args) {
                return value
            }
            // UserDefaults only when the launch arg was actually passed (avoids sticky defaults).
            guard hasFlag(name) else { return nil }
            return defaults.string(forKey: name)
        }

        func bool(_ name: String) -> Bool {
            if let value = argumentValue(name, in: args) {
                return value.uppercased() == "YES" || value == "1" || value.lowercased() == "true"
            }
            guard hasFlag(name) else { return false }
            return defaults.bool(forKey: name)
        }

        func int(_ name: String) -> Int? {
            if let value = argumentValue(name, in: args) {
                return Int(value)
            }
            guard hasFlag(name), defaults.object(forKey: name) != nil else { return nil }
            return defaults.integer(forKey: name)
        }

        func double(_ name: String) -> Double? {
            if let value = argumentValue(name, in: args) {
                return Double(value)
            }
            guard hasFlag(name), defaults.object(forKey: name) != nil else { return nil }
            return defaults.double(forKey: name)
        }

        #if DEBUG
        let omrAutoDownload = bool("SROMRAutoDownload")
        let omrAutoRead = bool("SROMRAutoRead")
        let reviewFixture = string("SRReview")
        let fixDemo = bool("SRFixDemo")
        #else
        let omrAutoDownload = false
        let omrAutoRead = false
        let reviewFixture: String? = nil
        let fixDemo = false
        #endif

        return LaunchConfiguration(
            scoreID: string("SRScore"),
            autoplay: bool("SRAutoplay"),
            demoChanges: bool("SRDemoChanges"),
            transpose: int("SRTranspose"),
            tempo: double("SRTempo"),
            instrumentName: string("SRInstrument"),
            openCapture: bool("SRCapture"),
            importLatest: int("SRImportLatest"),
            omrAutoDownload: omrAutoDownload,
            omrAutoRead: omrAutoRead,
            reviewFixture: reviewFixture,
            fixDemo: fixDemo
        )
    }

    private static func argumentValue(_ name: String, in args: [String]) -> String? {
        let flag = "-\(name)"
        guard let idx = args.firstIndex(of: flag), args.indices.contains(idx + 1) else {
            return nil
        }
        return args[idx + 1]
    }
}
