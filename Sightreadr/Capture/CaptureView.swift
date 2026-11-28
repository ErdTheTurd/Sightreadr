import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

/// Multi-page capture session: VisionKit scan (when supported) or Photos import.
struct CaptureView: View {
    @Bindable var session: CaptureSession

    var importLatestCount: Int? = nil

    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showScanner = false
    @State private var didImportLatest = false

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
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Reading printed notation comes next.")
                        .font(.system(.body, design: .serif).weight(.semibold))
                        .foregroundStyle(SightreadTheme.ink)
                    Text("Sightread doesn't read photos yet, so nothing here will play.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .listRowBackground(SightreadTheme.paper)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Capture")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            EditButton()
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
        .onAppear {
            print("[Sightread] screen=capture")
            importLatestIfNeeded()
        }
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

    // MARK: - Launch: import latest from library

    private func importLatestIfNeeded() {
        guard let count = importLatestCount, count > 0, !didImportLatest else { return }
        didImportLatest = true
        Task {
            await importLatestPhotos(count: count)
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
