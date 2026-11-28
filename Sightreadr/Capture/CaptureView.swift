import os
import Photos
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

/// Multi-page capture session: VisionKit scan (when supported) or Photos import.
struct CaptureView: View {
    @Bindable var session: CaptureSession
    @Environment(OMRModelStore.self) private var modelStore

    var importLatestCount: Int? = nil
    var autoDownloadModels: Bool = false
    var autoRead: Bool = false

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showScanner = false
    @State private var didImportLatest = false
    @State private var didHandleAutoDownload = false
    @State private var didHandleAutoRead = false

    @State private var showModelDownload = false
    @State private var autoStartDownload = false
    @State private var pendingReadAfterDownload = false

    @State private var isReading = false
    @State private var readProgressMessage: String?
    @State private var readErrorMessage: String?
    @State private var readTask: Task<Void, Never>?
    @State private var reviewPayload: ReviewPayload?

    private let omrLog = Logger(subsystem: "com.sightread.app", category: "omr")

    var body: some View {
        List {
            Section {
                if VNDocumentCameraViewController.isSupported {
                    Button {
                        showScanner = true
                    } label: {
                        Label("Scan with camera", systemImage: "camera.viewfinder")
                    }
                    .tint(SightreadTheme.accent)
                    .disabled(isReading)
                } else {
                    Text("The camera isn't available on this device. Import photos instead.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                }

                PhotosPicker(
                    selection: $pickerItems,
                    maxSelectionCount: 24,
                    matching: .images
                ) {
                    Label("Import photos", systemImage: "photo.on.rectangle")
                }
                .tint(SightreadTheme.accent)
                .disabled(isReading)
            }

            if !session.pages.isEmpty {
                Section("Pages") {
                    ForEach(Array(session.pages.enumerated()), id: \.element.id) { index, page in
                        HStack(spacing: 14) {
                            Image(uiImage: page.image)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 64, height: 84)
                                .clipped()
                                .background(SightreadTheme.paper)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 2)
                                        .strokeBorder(Color.black.opacity(0.08), lineWidth: 1)
                                )

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Page \(index + 1)")
                                    .font(.body.weight(.medium))
                                Text(page.date, style: .time)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 4)
                    }
                    .onDelete(perform: session.remove)
                    .onMove(perform: session.move)
                    .deleteDisabled(isReading)
                    .moveDisabled(isReading)
                }

                Section {
                    readSection
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Capture")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            EditButton()
                .disabled(isReading)
        }
        .onChange(of: pickerItems) { _, items in
            Task { await importPickerItems(items) }
        }
        .sheet(isPresented: $showScanner) {
            DocumentCameraView { images in
                session.add(images: images)
                showScanner = false
            } onCancel: {
                showScanner = false
            }
        }
        .sheet(isPresented: $showModelDownload) {
            NavigationStack {
                ModelDownloadView(
                    store: modelStore,
                    autoStart: autoStartDownload,
                    onReady: {
                        showModelDownload = false
                        autoStartDownload = false
                        if pendingReadAfterDownload {
                            pendingReadAfterDownload = false
                            startRead()
                        }
                    },
                    onDismiss: {
                        showModelDownload = false
                        autoStartDownload = false
                        pendingReadAfterDownload = false
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") {
                            showModelDownload = false
                            autoStartDownload = false
                            pendingReadAfterDownload = false
                            modelStore.cancelDownload()
                        }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .navigationDestination(item: $reviewPayload) { payload in
            ScoreReviewView(
                score: payload.score,
                runFixDemo: LaunchConfiguration.current().fixDemo
            )
        }
        .onAppear {
            print("[Sightread] screen=capture")
            importLatestIfNeeded()
            handleAutoDownloadIfNeeded()
        }
        .onDisappear {
            cancelRead()
        }
    }

    // MARK: - Read section

    @ViewBuilder
    private var readSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isReading {
                HStack(alignment: .center, spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(SightreadTheme.accent)
                    Text(readProgressMessage ?? "Reading…")
                        .font(.body)
                        .foregroundStyle(SightreadTheme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Cancel") {
                        cancelRead()
                    }
                    .font(.body.weight(.medium))
                    .foregroundStyle(SightreadTheme.accent)
                }
                .padding(.vertical, 4)
            } else {
                Button {
                    requestReadScore()
                } label: {
                    Text("Read score")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(SightreadTheme.accent)

                if let readErrorMessage {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(readErrorMessage)
                            .font(.body)
                            .foregroundStyle(SightreadTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Try a flat page, good light, and keep the whole page in frame.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 4)
                }
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowBackground(SightreadTheme.paper)
    }

    // MARK: - Read flow

    /// - Parameter autoStartModelsIfNeeded: when models are missing, start the download
    ///   immediately (debug auto-read) instead of waiting for a Download tap.
    private func requestReadScore(autoStartModelsIfNeeded: Bool = false) {
        readErrorMessage = nil
        guard !session.pages.isEmpty else { return }
        if modelStore.isReady {
            startRead()
            return
        }

        pendingReadAfterDownload = true
        if showModelDownload {
            if autoStartModelsIfNeeded, case .notDownloaded = modelStore.state {
                modelStore.startDownload()
            }
        } else {
            autoStartDownload = autoStartModelsIfNeeded
            showModelDownload = true
        }
    }

    private func startRead() {
        guard !isReading, modelStore.isReady else { return }
        cancelRead()
        readErrorMessage = nil
        isReading = true
        readProgressMessage = "Preparing…"

        let pages = session.pages
        let encoderURL = modelStore.encoderURL
        let decoderURL = modelStore.decoderURL
        let start = CFAbsoluteTimeGetCurrent()
        omrLog.info("read start pages=\(pages.count)")

        readTask = Task {
            do {
                let vocabulary = try OMRVocabulary.loadBundled()
                let reader = OMRReader(
                    vocabulary: vocabulary,
                    encoderURL: encoderURL,
                    decoderURL: decoderURL
                )
                let cgImages = try pages.map { page -> CGImage in
                    try Self.cgImage(from: page.image)
                }
                let result = try await reader.read(pages: cgImages) { progress in
                    let message = Self.progressMessage(for: progress)
                    Task { @MainActor in
                        self.readProgressMessage = message
                    }
                }

                try Task.checkCancellation()

                let elapsed = CFAbsoluteTimeGetCurrent() - start
                await MainActor.run {
                    finishRead(result: result, elapsed: elapsed)
                }
            } catch is CancellationError {
                let elapsed = CFAbsoluteTimeGetCurrent() - start
                omrLog.info("read cancelled seconds=\(String(format: "%.2f", elapsed))")
                await MainActor.run {
                    isReading = false
                    readProgressMessage = nil
                    readTask = nil
                }
            } catch {
                let elapsed = CFAbsoluteTimeGetCurrent() - start
                omrLog.error(
                    "read failed seconds=\(String(format: "%.2f", elapsed)) error=\(error.localizedDescription, privacy: .public)"
                )
                await MainActor.run {
                    isReading = false
                    readProgressMessage = nil
                    readTask = nil
                    readErrorMessage = plainReadFailure(error)
                }
            }
        }
    }

    private func finishRead(result: OMRResult, elapsed: Double) {
        isReading = false
        readProgressMessage = nil
        readTask = nil

        let staffTotal = result.pageTimings.reduce(0) { $0 + $1.staffCount }
        omrLog.info(
            "read finish pages=\(result.pageTimings.count) systems=\(result.systemCount) notes=\(result.score.notes.count) seconds=\(String(format: "%.2f", elapsed))"
        )

        if result.systemCount == 0 || staffTotal == 0 {
            readErrorMessage = "No music staves were found on these pages."
            return
        }
        if result.score.notes.isEmpty {
            readErrorMessage = "Nothing readable was found on these pages."
            return
        }

        var score = result.score
        if score.title.isEmpty || score.title == "OMR" {
            score.title = "Scanned score"
        }
        reviewPayload = ReviewPayload(score: score)
    }

    private func cancelRead() {
        readTask?.cancel()
        readTask = nil
        if isReading {
            isReading = false
            readProgressMessage = nil
        }
    }

    private func plainReadFailure(_ error: Error) -> String {
        let text = error.localizedDescription
        if text.localizedCaseInsensitiveContains("stav") {
            return "No music staves were found on these pages."
        }
        if text.localizedCaseInsensitiveContains("onnx")
            || text.localizedCaseInsensitiveContains("model")
            || text.localizedCaseInsensitiveContains("session")
        {
            return "Reading couldn’t start. Try downloading the models again."
        }
        return "Reading didn’t finish. Please try again."
    }

    private static func progressMessage(for progress: OMRProgress) -> String {
        switch progress.stage {
        case .straighteningPage(let pageIndex, _):
            return "Straightening page \(pageIndex + 1)"
        case .readingSystem(let systemIndex, let systemCount):
            return "Reading line \(systemIndex + 1) of \(max(systemCount, 1))"
        }
    }

    private static func cgImage(from image: UIImage) throws -> CGImage {
        if let cg = image.cgImage {
            return cg
        }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        guard let cg = rendered.cgImage else {
            throw OMRError.reader("Could not prepare a page image for reading")
        }
        return cg
    }

    // MARK: - PhotosPicker

    private func importPickerItems(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        var images: [UIImage] = []
        for item in items {
            if let imported = try? await item.loadTransferable(type: ImportedImage.self) {
                images.append(imported.image)
            }
        }
        if !images.isEmpty {
            session.add(images: images)
            print("[Sightread] imported \(images.count) pages")
        }
        pickerItems = []
    }

    // MARK: - Launch: import latest / auto OMR

    private func importLatestIfNeeded() {
        guard let count = importLatestCount, count > 0, !didImportLatest else {
            if autoRead, !didHandleAutoRead, importLatestCount == nil || importLatestCount == 0 {
                // No import step; auto-read when pages already present.
                scheduleAutoReadIfNeeded()
            }
            return
        }
        didImportLatest = true
        Task {
            await importLatestPhotos(count: count)
            scheduleAutoReadIfNeeded()
        }
    }

    private func handleAutoDownloadIfNeeded() {
        guard autoDownloadModels, !didHandleAutoDownload else { return }
        didHandleAutoDownload = true
        guard !modelStore.isReady else { return }
        autoStartDownload = true
        showModelDownload = true
    }

    private func scheduleAutoReadIfNeeded() {
        guard autoRead, !didHandleAutoRead else { return }
        didHandleAutoRead = true
        guard !session.pages.isEmpty else {
            omrLog.info("autoRead skipped: no pages")
            return
        }
        // Allow the import UI / auto-download sheet to settle.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            requestReadScore(autoStartModelsIfNeeded: true)
        }
    }

    private func importLatestPhotos(count: Int) async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        print("[Sightread] photo authorization status=\(status.rawValue)")
        guard status == .authorized || status == .limited else {
            print("[Sightread] photo library access denied")
            return
        }

        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = count
        let result = PHAsset.fetchAssets(with: .image, options: options)

        var images: [UIImage] = []
        for index in 0..<result.count {
            let asset = result.object(at: index)
            if let image = await requestHighQualityImage(for: asset) {
                images.append(image)
            }
        }

        if !images.isEmpty {
            session.add(images: images)
        }
        print("[Sightread] imported \(images.count) pages")
    }

    private func requestHighQualityImage(for asset: PHAsset) async -> UIImage? {
        await withCheckedContinuation { continuation in
            let requestOptions = PHImageRequestOptions()
            requestOptions.deliveryMode = .highQualityFormat
            requestOptions.isNetworkAccessAllowed = true
            requestOptions.resizeMode = .fast

            var resumed = false
            PHImageManager.default().requestImage(
                for: asset,
                targetSize: CGSize(width: 1600, height: 1600),
                contentMode: .aspectFit,
                options: requestOptions
            ) { image, info in
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if degraded { return }
                guard !resumed else { return }
                resumed = true
                let cancelled = (info?[PHImageCancelledKey] as? Bool) ?? false
                if cancelled || info?[PHImageErrorKey] != nil {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: image)
            }
        }
    }
}

/// Navigation payload for the post-OMR review screen.
private struct ReviewPayload: Identifiable, Hashable {
    let id: UUID
    var score: Score

    init(score: Score) {
        self.id = UUID()
        self.score = score
    }
}

/// PhotosPicker transferable that yields a `UIImage`.
struct ImportedImage: Transferable {
    let image: UIImage

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { data in
            guard let image = UIImage(data: data) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return ImportedImage(image: image)
        }
    }
}

// MARK: - VisionKit wrapper

struct DocumentCameraView: UIViewControllerRepresentable {
    var onFinish: ([UIImage]) -> Void
    var onCancel: () -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish, onCancel: onCancel)
    }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onFinish: ([UIImage]) -> Void
        let onCancel: () -> Void

        init(onFinish: @escaping ([UIImage]) -> Void, onCancel: @escaping () -> Void) {
            self.onFinish = onFinish
            self.onCancel = onCancel
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFinishWith scan: VNDocumentCameraScan
        ) {
            var images: [UIImage] = []
            for i in 0..<scan.pageCount {
                images.append(scan.imageOfPage(at: i))
            }
            onFinish(images)
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            onCancel()
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFailWithError error: Error
        ) {
            print("[Sightread] ERROR document camera: \(error.localizedDescription)")
            onCancel()
        }
    }
}
