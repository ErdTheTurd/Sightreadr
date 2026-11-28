import Foundation

/// Token tables and constants from `homr-vocab.json` (Staff2Score / homr).
nonisolated struct OMRVocabulary: Sendable {
    let rhythm: [String]
    let pitch: [String]
    let lift: [String]
    let position: [String]
    let articulation: [String]
    let slur: [String]

    let bos: Int
    let eos: Int
    let nonote: Int
    let maxSeqLen: Int
    let mean: Float
    let std: Float

    static func loadBundled(bundle: Bundle = .main) throws -> OMRVocabulary {
        guard let url = bundle.url(forResource: "homr-vocab", withExtension: "json", subdirectory: "OMR")
            ?? bundle.url(forResource: "homr-vocab", withExtension: "json")
        else {
            throw OMRError.vocabulary("homr-vocab.json not found in the app bundle")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw OMRError.vocabulary("Could not read homr-vocab.json: \(error.localizedDescription)")
        }
        return try decode(data)
    }

    static func decode(_ data: Data) throws -> OMRVocabulary {
        let raw: RawFile
        do {
            raw = try JSONDecoder().decode(RawFile.self, from: data)
        } catch {
            throw OMRError.vocabulary("Invalid homr-vocab.json: \(error.localizedDescription)")
        }
        return OMRVocabulary(
            rhythm: raw.vocab.rhythm,
            pitch: raw.vocab.pitch,
            lift: raw.vocab.lift,
            position: raw.vocab.position,
            articulation: raw.vocab.articulation,
            slur: raw.vocab.slur,
            bos: raw.bos,
            eos: raw.eos,
            nonote: raw.nonote,
            maxSeqLen: raw.max_seq_len,
            mean: raw.mean,
            std: raw.std
        )
    }

    func rhythmToken(at index: Int) -> String? {
        rhythm.indices.contains(index) ? rhythm[index] : nil
    }

    func pitchToken(at index: Int) -> String? {
        pitch.indices.contains(index) ? pitch[index] : nil
    }

    func liftToken(at index: Int) -> String? {
        lift.indices.contains(index) ? lift[index] : nil
    }

    func positionToken(at index: Int) -> String? {
        position.indices.contains(index) ? position[index] : nil
    }

    func articulationToken(at index: Int) -> String? {
        articulation.indices.contains(index) ? articulation[index] : nil
    }

    func slurToken(at index: Int) -> String? {
        slur.indices.contains(index) ? slur[index] : nil
    }

    private struct RawFile: Decodable {
        struct Vocab: Decodable {
            let rhythm: [String]
            let pitch: [String]
            let lift: [String]
            let position: [String]
            let articulation: [String]
            let slur: [String]
        }

        let vocab: Vocab
        let bos: Int
        let eos: Int
        let nonote: Int
        let max_seq_len: Int
        let mean: Float
        let std: Float
    }
}
