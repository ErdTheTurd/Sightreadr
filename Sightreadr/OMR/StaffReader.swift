import Foundation

/// One homr symbol: rhythm / pitch / lift / position token strings.
nonisolated struct OMRSymbol: Sendable, Hashable {
    var rhythm: String
    var pitch: String
    var lift: String
    var position: String
}

/// Runs the Staff2Score encoder + greedy decoder on a 256×1280 canvas (IO.md).
nonisolated final class StaffReader: @unchecked Sendable {
    private let vocabulary: OMRVocabulary
    private let encoderPath: String
    private let decoderPath: String

    private var encoderSession: OnnxSession?
    private var decoderSession: OnnxSession?
    private var decoderCache: DecoderCache?

    init(vocabulary: OMRVocabulary, encoderURL: URL, decoderURL: URL) {
        self.vocabulary = vocabulary
        self.encoderPath = encoderURL.path
        self.decoderPath = decoderURL.path
    }

    private func ensureSessions() throws {
        if encoderSession == nil {
            encoderSession = try OnnxSession(modelPath: encoderPath)
        }
        if decoderSession == nil {
            decoderSession = try OnnxSession(modelPath: decoderPath)
        }
        if decoderCache == nil {
            decoderCache = try DecoderCache()
        }
    }

    /// Normalize canvas pixels: `v = ((p/255) - mean) / std`, layout `[1,1,256,1280]`.
    func normalizeCanvas(_ canvas: GrayImage) throws -> [Float] {
        guard canvas.width == 1280, canvas.height == 256 else {
            throw OMRError.reader("canvas must be 256×1280, got \(canvas.height)×\(canvas.width)")
        }
        let mean = vocabulary.mean
        let std = vocabulary.std
        var out = [Float](repeating: 0, count: 256 * 1280)
        canvas.pixels.withUnsafeBufferPointer { srcBuf in
            let src = srcBuf.baseAddress!
            out.withUnsafeMutableBufferPointer { dstBuf in
                let dst = dstBuf.baseAddress!
                let n = 256 * 1280
                for i in 0..<n {
                    dst[i] = ((Float(src[i]) / 255.0) - mean) / std
                }
            }
        }
        return out
    }

    /// Greedy decode one system canvas into symbols.
    func predict(canvas: GrayImage) throws -> [OMRSymbol] {
        try ensureSessions()
        guard let encoder = encoderSession, let decoder = decoderSession, let cache = decoderCache else {
            throw OMRError.reader("ONNX sessions failed to initialize")
        }

        let input = try normalizeCanvas(canvas)
        let context = try encoder.runEncoder(input: input)
        try cache.reset()

        let bos = Int64(vocabulary.bos)
        let eos = vocabulary.eos
        let maxLen = vocabulary.maxSeqLen

        // Step 0: BOS=1 for rhythms, pitchs, lifts, articulations, slurs.
        var tokens: [Int64] = [bos, bos, bos, bos, bos]
        var symbols: [OMRSymbol] = []

        for step in 0..<maxLen {
            let contextLen: Int64 = (step == 0) ? 1280 : 0
            let argmax = try decoder.runDecoderStep(
                tokens: tokens,
                context: context,
                contextLen: contextLen,
                step: Int64(step),
                cache: cache
            )
            // outArgmax: rhythm, pitch, lift, position, articulation, slur
            let rIdx = Int(argmax[0])
            let pIdx = Int(argmax[1])
            let lIdx = Int(argmax[2])
            let posIdx = Int(argmax[3])
            let aIdx = Int(argmax[4])
            let sIdx = Int(argmax[5])

            if rIdx == eos {
                break
            }

            let rhythm = vocabulary.rhythmToken(at: rIdx) ?? "PAD"
            let pitch = vocabulary.pitchToken(at: pIdx) ?? "_"
            let lift = vocabulary.liftToken(at: lIdx) ?? "_"
            let position = vocabulary.positionToken(at: posIdx) ?? "."
            if rhythm != "PAD" && rhythm != "BOS" && rhythm != "EOS" {
                symbols.append(OMRSymbol(rhythm: rhythm, pitch: pitch, lift: lift, position: position))
            }

            // Next step feeds previous argmax of rhythm, pitch, lift, articulation, slur.
            tokens = [Int64(rIdx), Int64(pIdx), Int64(lIdx), Int64(aIdx), Int64(sIdx)]
        }

        return symbols
    }

    /// `is_upper_or_has_no_position` — keep "upper" or "." / empty for single-staff systems.
    static func isUpperOrHasNoPosition(_ position: String) -> Bool {
        position == "upper" || position == "." || position.isEmpty
    }

    /// Filter symbols for a single-staff system (drop "lower" / "lower2" / "upper2").
    static func filterSingleStaff(_ symbols: [OMRSymbol]) -> [OMRSymbol] {
        symbols.filter { isUpperOrHasNoPosition($0.position) }
    }
}
