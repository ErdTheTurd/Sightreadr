import Foundation

/// Debug launch arguments for automated simulator verification.
struct LaunchConfiguration: Sendable {
    var scoreID: String?
    var autoplay: Bool
    var demoChanges: Bool
    var transpose: Int?
    var tempo: Double?
    var instrumentName: String?
    var openCapture: Bool
    var importLatest: Int?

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

        return LaunchConfiguration(
            scoreID: string("SRScore"),
            autoplay: bool("SRAutoplay"),
            demoChanges: bool("SRDemoChanges"),
            transpose: int("SRTranspose"),
            tempo: double("SRTempo"),
            instrumentName: string("SRInstrument"),
            openCapture: bool("SRCapture"),
            importLatest: int("SRImportLatest")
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
