import Foundation

/// A catalog entry for a bundled MusicXML fixture.
nonisolated struct ScoreLibraryItem: Sendable, Identifiable, Hashable {
    var id: String
    var title: String
    var subtitle: String
    /// Bundle resource name (no extension).
    var resourceName: String
}

/// Loads and caches the three bundled MusicXML fixtures.
nonisolated final class ScoreLibrary: @unchecked Sendable {
    static let shared = ScoreLibrary()

    let items: [ScoreLibraryItem] = [
        ScoreLibraryItem(
            id: "c-major-scale",
            title: "C Major Scale",
            subtitle: "Practice scale",
            resourceName: "c-major-scale"
        ),
        ScoreLibraryItem(
            id: "ode-to-joy",
            title: "Ode to Joy",
            subtitle: "Ludwig van Beethoven (melody)",
            resourceName: "ode-to-joy"
        ),
        ScoreLibraryItem(
            id: "little-minuet",
            title: "Little Minuet",
            subtitle: "Sightreadr sample",
            resourceName: "little-minuet"
        ),
    ]

    private var cache: [String: Score] = [:]
    private let lock = NSLock()

    private init() {}

    /// Parses the fixture on demand and caches the result.
    func score(for item: ScoreLibraryItem) throws -> Score {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[item.id] {
            return cached
        }
        guard let url = Bundle.main.url(forResource: item.resourceName, withExtension: "musicxml") else {
            throw MusicXMLParseError.malformed(
                "Missing bundled resource \(item.resourceName).musicxml"
            )
        }
        let score = try MusicXMLParser.parse(url: url)
        cache[item.id] = score
        return score
    }

    /// Convenience lookup by id.
    func item(id: String) -> ScoreLibraryItem? {
        items.first { $0.id == id }
    }

    func clearCache() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
    }
}
