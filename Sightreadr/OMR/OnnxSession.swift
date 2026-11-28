import Foundation

/// Thin Swift wrapper over the ORT C bridge. Safe to use off the main actor.
nonisolated final class OnnxSession: @unchecked Sendable {
    private let handle: ORTSessionRef

    init(modelPath: String, intraThreads: Int = 2) throws {
        var session: ORTSessionRef?
        if let err = ort_session_create(modelPath, Int32(intraThreads), &session) {
            let message = String(cString: err)
            ort_free_error(err)
            throw OMRError.bridge(message)
        }
        guard let session else {
            throw OMRError.bridge("ort_session_create returned a null session")
        }
        handle = session
    }

    deinit {
        ort_session_release(handle)
    }

    /// Runs the homr encoder. `input` must be 1×1×256×1280; returns 1×1280×512.
    func runEncoder(input: [Float]) throws -> [Float] {
        let expectedIn = 1 * 1 * 256 * 1280
        let expectedOut = 1 * 1280 * 512
        guard input.count == expectedIn else {
            throw OMRError.bridge("encoder input count \(input.count) != \(expectedIn)")
        }
        var output = [Float](repeating: 0, count: expectedOut)
        let status = input.withUnsafeBufferPointer { inBuf -> UnsafeMutablePointer<CChar>? in
            output.withUnsafeMutableBufferPointer { outBuf in
                ort_run_encoder(handle, inBuf.baseAddress, outBuf.baseAddress)
            }
        }
        if let status {
            let message = String(cString: status)
            ort_free_error(status)
            throw OMRError.bridge(message)
        }
        return output
    }

    /// Runs one homr decoder step; returns argmax indices for the six streams.
    func runDecoderStep(
        tokens: [Int64],
        context: [Float],
        contextLen: Int64,
        step: Int64,
        cache: DecoderCache
    ) throws -> [Int32] {
        guard tokens.count == 5 else {
            throw OMRError.bridge("decoder tokens count \(tokens.count) != 5")
        }
        let expectedCtx = Int(contextLen) * 512
        guard contextLen == 0 || context.count >= expectedCtx else {
            throw OMRError.bridge("decoder context too short for contextLen \(contextLen)")
        }

        var outArgmax = [Int32](repeating: 0, count: 6)
        let status = tokens.withUnsafeBufferPointer { tokBuf -> UnsafeMutablePointer<CChar>? in
            context.withUnsafeBufferPointer { ctxBuf in
                outArgmax.withUnsafeMutableBufferPointer { outBuf in
                    ort_run_decoder_step(
                        handle,
                        tokBuf.baseAddress,
                        contextLen > 0 ? ctxBuf.baseAddress : nil,
                        contextLen,
                        step,
                        cache.pointer,
                        outBuf.baseAddress
                    )
                }
            }
        }
        if let status {
            let message = String(cString: status)
            ort_free_error(status)
            throw OMRError.bridge(message)
        }
        return outArgmax
    }
}

/// Owns the 32 KV-cache OrtValues across decoder steps.
nonisolated final class DecoderCache: @unchecked Sendable {
    fileprivate let pointer: OpaquePointer

    init() throws {
        var cache: OpaquePointer?
        if let err = ort_decoder_cache_create(&cache) {
            let message = String(cString: err)
            ort_free_error(err)
            throw OMRError.bridge(message)
        }
        guard let cache else {
            throw OMRError.bridge("ort_decoder_cache_create returned null")
        }
        pointer = cache
    }

    func reset() throws {
        if let err = ort_decoder_cache_reset(pointer) {
            let message = String(cString: err)
            ort_free_error(err)
            throw OMRError.bridge(message)
        }
    }

    deinit {
        ort_decoder_cache_release(pointer)
    }
}
