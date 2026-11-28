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

    /// Pauses an in-flight download. Resume data is kept so `startDownload` can continue.
    func cancelDownload() {
        userCancelled = true
        downloadTask?.cancel()
        activeSession?.invalidateAndCancel()
        activeSession = nil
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

    private func resumeDataURL(for model: ModelFile) -> URL {
        resumeCacheDirectory.appendingPathComponent(model.name + ".resume")
    }

    // MARK: - Download pipeline

    @MainActor
    private func runDownloadPipeline() async {
        do {
            try prepareModelsDirectory()
            try fileManager.createDirectory(at: resumeCacheDirectory, withIntermediateDirectories: true)

            let totalBytes = Self.models.reduce(Int64(0)) { $0 + $1.byteSize }
            var completedBytes: Int64 = 0
            state = .downloading(progress: 0, total: totalBytes)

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
                        self?.state = .downloading(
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

    // MARK: - URLSession download with resume

    private func download(
        model: ModelFile,
        destination: URL,
        onProgress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let resumeURL = resumeDataURL(for: model)
        let resumeData = try? Data(contentsOf: resumeURL)

        let delegate = ModelDownloadDelegate(onProgress: onProgress)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        activeSession = session
        defer {
            session.finishTasksAndInvalidate()
            if activeSession === session {
                activeSession = nil
            }
        }

        let task: URLSessionDownloadTask
        if let resumeData {
            task = session.downloadTask(withResumeData: resumeData)
        } else {
            task = session.downloadTask(with: model.url)
        }

        let tempURL: URL
        do {
            tempURL = try await delegate.start(task)
            try? fileManager.removeItem(at: resumeURL)
        } catch let error as ModelDownloadDelegate.ResumeError {
            try? error.resumeData.write(to: resumeURL, options: .atomic)
            throw error.underlying
        } catch {
            if let data = delegate.capturedResumeData {
                try? data.write(to: resumeURL, options: .atomic)
            }
            throw error
        }

        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: tempURL, to: destination)
        excludeFromBackup(destination)

        guard fileHasExpectedSize(destination, expected: model.byteSize) else {
            let size = (try? fileManager.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? -1
            try? fileManager.removeItem(at: destination)
            throw OMRError.modelStore(
                "Unexpected size for \(model.name): expected \(model.byteSize) bytes, got \(size)"
            )
        }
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

private final class ModelDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    struct ResumeError: Error {
        let resumeData: Data
        let underlying: Error
    }

    private let onProgress: @Sendable (Int64) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private(set) var capturedResumeData: Data?

    init(onProgress: @escaping @Sendable (Int64) -> Void) {
        self.onProgress = onProgress
    }

    func start(_ task: URLSessionDownloadTask) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            task.resume()
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // Must copy before this method returns — the temp file is deleted afterward.
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("omr-\(UUID().uuidString).onnx")
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: location, to: dest)
            continuation?.resume(returning: dest)
        } catch {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let nsError = error as NSError
        if let resume = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            capturedResumeData = resume
            continuation?.resume(throwing: ResumeError(resumeData: resume, underlying: error))
        } else {
            continuation?.resume(throwing: error)
        }
        continuation = nil
    }
}
