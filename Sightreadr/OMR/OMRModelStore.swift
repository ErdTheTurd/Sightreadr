import CryptoKit
import Foundation
import Observation
import os

/// Downloads, verifies, and locates the on-device Staff2Score ONNX models.
@Observable
final class OMRModelStore {

    enum State: Equatable {
        case notDownloaded
        case downloading(progress: Int64, total: Int64)
        case verifying
        case ready
        case failed(message: String)
    }

    private(set) var state: State = .notDownloaded {
        didSet { logStateTransition(from: oldValue, to: state) }
    }

    var isReady: Bool {
        if case .ready = state { return true }
        return false
    }

    /// Combined size of both model files (for download UI copy).
    var totalByteSize: Int64 {
        Self.models.reduce(Int64(0)) { $0 + $1.byteSize }
    }

    /// Encoder model path once `isReady`.
    var encoderURL: URL {
        modelsDirectory.appendingPathComponent(Self.models[0].name)
    }

    /// Decoder model path once `isReady`.
    var decoderURL: URL {
        modelsDirectory.appendingPathComponent(Self.models[1].name)
    }

    private let fileManager: FileManager
    private var downloadTask: Task<Void, Never>?
    private var activeSession: URLSession?
    /// Retained so pause can cancel it. Bytes already written stay in the partial file.
    private var activeDataTask: URLSessionDataTask?
    /// Set by `cancelDownload` so a pause is not reported as a hard failure.
    private var userCancelled = false
    private let logger = Logger(subsystem: "com.sightread.app", category: "omr")

    private static let modelsVersion = "omr-models-v1"

    private static let models: [ModelFile] = [
        ModelFile(
            name: "homr-encoder-509.onnx",
            url: URL(string: "https://github.com/ErdTheTurd/Sightreadr/releases/download/omr-models-v1/homr-encoder-509.onnx")!,
            byteSize: 52_861_122,
            sha256: "ee5767286c60dc3d567fe72b6560e7285261ede1535b4215153c199ab3057559"
        ),
        ModelFile(
            name: "homr-decoder-509.onnx",
            url: URL(string: "https://github.com/ErdTheTurd/Sightreadr/releases/download/omr-models-v1/homr-decoder-509.onnx")!,
            byteSize: 47_356_003,
            sha256: "99a6ac39770616bc1a20d6c409bb85fbbe21ba47f972984f9ef834fb5741b96f"
        ),
    ]

    private struct ModelFile: Sendable {
        let name: String
        let url: URL
        let byteSize: Int64
        let sha256: String
    }

    private struct VerifiedManifest: Codable, Equatable {
        var hashes: [String: String]
    }

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
        refreshStateFromDisk()
    }

    /// Fast offline readiness check used at launch (no hashing).
    func refreshStateFromDisk() {
        state = isVerifiedOnDisk() ? .ready : .notDownloaded
    }

    func startDownload() {
        guard downloadTask == nil else { return }
        if isVerifiedOnDisk() {
            state = .ready
            return
        }

        userCancelled = false
        downloadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runDownloadPipeline()
            self.downloadTask = nil
        }
    }

    /// Pauses an in-flight download. Bytes already received stay in the model's partial
    /// file, so `startDownload` continues from there with an HTTP Range request.
    func cancelDownload() {
        userCancelled = true
        activeDataTask?.cancel()
        activeDataTask = nil
        activeSession?.finishTasksAndInvalidate()
        activeSession = nil
        downloadTask?.cancel()
        downloadTask = nil
        if !isVerifiedOnDisk() {
            state = .notDownloaded
        }
    }

    // MARK: - Paths

    private var modelsDirectory: URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return appSupport
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent(Self.modelsVersion, isDirectory: true)
    }

    private var verifiedURL: URL {
        modelsDirectory.appendingPathComponent("verified.json")
    }

    private var resumeCacheDirectory: URL {
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return caches.appendingPathComponent("OMRModelResume", isDirectory: true)
    }

    /// Bytes received so far for a model that has not finished downloading.
    private func partialDataURL(for model: ModelFile) -> URL {
        resumeCacheDirectory.appendingPathComponent(model.name + ".partial")
    }

    private func fileSize(_ url: URL) -> Int64 {
        guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64
        else {
            return 0
        }
        return size
    }

    // MARK: - Download pipeline

    @MainActor
    private func runDownloadPipeline() async {
        do {
            try prepareModelsDirectory()
            try fileManager.createDirectory(at: resumeCacheDirectory, withIntermediateDirectories: true)

            let totalBytes = Self.models.reduce(Int64(0)) { $0 + $1.byteSize }
            var completedBytes: Int64 = 0
            var savedBytes: Int64 = 0
            for model in Self.models {
                let dest = modelsDirectory.appendingPathComponent(model.name)
                if fileHasExpectedSize(dest, expected: model.byteSize) {
                    savedBytes += model.byteSize
                } else {
                    savedBytes += min(fileSize(partialDataURL(for: model)), model.byteSize)
                    break
                }
            }
            state = .downloading(progress: savedBytes, total: totalBytes)

            for model in Self.models {
                try Task.checkCancellation()
                let dest = modelsDirectory.appendingPathComponent(model.name)
                if fileHasExpectedSize(dest, expected: model.byteSize) {
                    completedBytes += model.byteSize
                    state = .downloading(progress: completedBytes, total: totalBytes)
                    continue
                }

                let baseCompleted = completedBytes
                try await download(model: model, destination: dest) { [weak self] written in
                    Task { @MainActor in
                        // Ignore progress delivered after a pause or failure.
                        guard let self, case .downloading = self.state else { return }
                        self.state = .downloading(
                            progress: min(baseCompleted + written, totalBytes),
                            total: totalBytes
                        )
                    }
                }
                completedBytes += model.byteSize
                state = .downloading(progress: completedBytes, total: totalBytes)
            }

            state = .verifying
            var hashes: [String: String] = [:]
            for model in Self.models {
                try Task.checkCancellation()
                let dest = modelsDirectory.appendingPathComponent(model.name)
                let digest = try await Task.detached(priority: .userInitiated) {
                    try Self.sha256Hex(ofFileAt: dest)
                }.value
                guard digest == model.sha256 else {
                    logger.error(
                        "verification failed name=\(model.name, privacy: .public) expected=\(model.sha256, privacy: .public) got=\(digest, privacy: .public)"
                    )
                    try? fileManager.removeItem(at: dest)
                    try? fileManager.removeItem(at: verifiedURL)
                    throw OMRError.modelStore(
                        "SHA-256 mismatch for \(model.name): expected \(model.sha256), got \(digest). The file was deleted; please try again."
                    )
                }
                logger.info(
                    "verification ok name=\(model.name, privacy: .public) bytes=\(model.byteSize) sha256=\(digest, privacy: .public)"
                )
                hashes[model.name] = digest
                excludeFromBackup(dest)
            }

            let manifest = VerifiedManifest(hashes: hashes)
            let data = try JSONEncoder().encode(manifest)
            try data.write(to: verifiedURL, options: .atomic)
            excludeFromBackup(verifiedURL)

            logger.info("verification complete models=\(Self.models.count) totalBytes=\(totalBytes)")
            state = .ready
        } catch is CancellationError {
            logger.info("download cancelled")
            userCancelled = false
            if !isVerifiedOnDisk() {
                state = .notDownloaded
            }
        } catch {
            if userCancelled {
                logger.info("download paused")
                userCancelled = false
                if !isVerifiedOnDisk() {
                    state = .notDownloaded
                }
            } else {
                state = .failed(message: error.localizedDescription)
            }
        }
    }

    private func logStateTransition(from old: State, to new: State) {
        guard old != new else { return }
        switch new {
        case .notDownloaded:
            logger.info("modelStore state=notDownloaded")
        case .downloading(let progress, let total):
            // Avoid flooding logs: only log when crossing a model boundary or starting.
            if case .downloading(let prev, _) = old, abs(progress - prev) < 512_000, progress != 0, progress != total {
                break
            }
            logger.info("modelStore state=downloading bytes=\(progress)/\(total)")
        case .verifying:
            logger.info("modelStore state=verifying")
        case .ready:
            logger.info("modelStore state=ready")
        case .failed(let message):
            logger.error("modelStore state=failed message=\(message, privacy: .public)")
        }
    }

    private func prepareModelsDirectory() throws {
        try fileManager.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
        excludeFromBackup(modelsDirectory)
    }

    private func excludeFromBackup(_ url: URL) {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutable = url
        try? mutable.setResourceValues(values)
    }

    private func fileHasExpectedSize(_ url: URL, expected: Int64) -> Bool {
        guard fileManager.fileExists(atPath: url.path),
              let attrs = try? fileManager.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int64
        else {
            return false
        }
        return size == expected
    }

    /// Manifest + both files present; no hashing (fast / offline).
    private func isVerifiedOnDisk() -> Bool {
        guard let data = try? Data(contentsOf: verifiedURL),
              let manifest = try? JSONDecoder().decode(VerifiedManifest.self, from: data)
        else {
            return false
        }
        for model in Self.models {
            guard manifest.hashes[model.name] == model.sha256 else { return false }
            let path = modelsDirectory.appendingPathComponent(model.name).path
            guard fileManager.fileExists(atPath: path) else { return false }
        }
        return true
    }

    // MARK: - Download with partial-file resume

    /// Downloads one model into its destination, continuing from any bytes already saved in
    /// its partial file.
    ///
    /// The bytes are written to the partial file as they arrive, and the file is kept when
    /// the download is paused or fails, so the next attempt asks the server only for the
    /// missing range. This does not rely on URLSession resume data, which
    /// cancel-by-producing-resume-data does not produce for every server and which
    /// invalidateAndCancel discards.
    private func download(
        model: ModelFile,
        destination: URL,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let partialURL = partialDataURL(for: model)
        if !fileManager.fileExists(atPath: partialURL.path) {
            fileManager.createFile(atPath: partialURL.path, contents: nil)
        }
        var offset = fileSize(partialURL)
        if offset > model.byteSize {
            // Corrupt leftover: start this file again.
            try? fileManager.removeItem(at: partialURL)
            fileManager.createFile(atPath: partialURL.path, contents: nil)
            offset = 0
        }
        // Drop resume data left by older versions.
        try? fileManager.removeItem(at: resumeCacheDirectory.appendingPathComponent(model.name + ".resume"))

        if offset < model.byteSize {
            var request = URLRequest(url: model.url)
            if offset > 0 {
                request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            }
            logger.info(
                "modelStore download file=\(model.name, privacy: .public) fromByte=\(offset)"
            )

            let delegate = ModelPartialDownloadDelegate(
                partialURL: partialURL,
                offset: offset,
                onProgress: onProgress
            )
            let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
            activeSession = session
            defer {
                session.finishTasksAndInvalidate()
                if activeSession === session {
                    activeSession = nil
                }
                activeDataTask = nil
            }

            let task = session.dataTask(with: request)
            activeDataTask = task
            try await delegate.start(task)
        }

        let size = fileSize(partialURL)
        guard size == model.byteSize else {
            if size > model.byteSize {
                try? fileManager.removeItem(at: partialURL)
            }
            throw OMRError.modelStore(
                "Unexpected size for \(model.name): expected \(model.byteSize) bytes, got \(size)"
            )
        }

        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: partialURL, to: destination)
        excludeFromBackup(destination)
    }

    // MARK: - Hashing

    nonisolated private static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try Foundation.FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Download delegate

/// Streams a model download into its partial file and reports progress as
/// (bytes already saved before this request) + (bytes received now).
private final class ModelPartialDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let partialURL: URL
    private let offset: Int64
    private let onProgress: @Sendable (Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var handle: FileHandle?
    private var received: Int64 = 0
    private var restarted = false
    private var failure: Error?
    private let lock = NSLock()

    init(partialURL: URL, offset: Int64, onProgress: @escaping @Sendable (Int64) -> Void) {
        self.partialURL = partialURL
        self.offset = offset
        self.onProgress = onProgress
    }

    func start(_ task: URLSessionDataTask) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            lock.lock()
            continuation = cont
            lock.unlock()
            task.resume()
        }
    }

    private func finish(_ error: Error?) {
        lock.lock()
        let cont = continuation
        continuation = nil
        try? handle?.close()
        handle = nil
        lock.unlock()
        guard let cont else { return }
        if let error {
            cont.resume(throwing: error)
        } else {
            cont.resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        do {
            if offset > 0, status == 206 {
                handle = try FileHandle(forWritingTo: partialURL)
                try handle?.seekToEnd()
            } else if status == 200 {
                // Full body (the server ignored the Range request): start this file over.
                FileManager.default.createFile(atPath: partialURL.path, contents: nil)
                handle = try FileHandle(forWritingTo: partialURL)
                restarted = offset > 0
                if restarted { onProgress(0) }
            } else if offset > 0, status == 416, fileSizeOnDisk() == offset {
                // Range not satisfiable: the partial file already holds everything.
                completionHandler(.cancel)
                finish(nil)
                return
            } else {
                failure = OMRError.modelStore("The download server returned HTTP \(status).")
                completionHandler(.cancel)
                finish(failure)
                return
            }
        } catch {
            failure = error
            completionHandler(.cancel)
            finish(error)
            return
        }
        completionHandler(.allow)
    }

    private func fileSizeOnDisk() -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: partialURL.path)[.size] as? Int64) ?? nil) ?? 0
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handle else { return }
        do {
            try handle.write(contentsOf: data)
        } catch {
            failure = error
            dataTask.cancel()
            return
        }
        received += Int64(data.count)
        onProgress(received + (restarted ? 0 : offset))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let failure {
            finish(failure)
        } else {
            finish(error)
        }
    }
}
