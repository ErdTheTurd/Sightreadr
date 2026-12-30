import SwiftUI

/// One-time download of on-device recognition models, driven by `OMRModelStore`.
struct ModelDownloadView: View {
    @Bindable var store: OMRModelStore

    /// When true, begin downloading as soon as the view appears (if not already ready).
    var autoStart: Bool = false
    /// Called after a brief “Ready” moment so the caller can dismiss and continue reading.
    var onReady: () -> Void
    /// Dismiss without reading (e.g. “Not now”).
    var onDismiss: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var didAutoStart = false
    @State private var didAnnounceReady = false

    private var totalBytes: Int64 { store.totalByteSize }

    var body: some View {
        GeometryReader { geo in
            let wide = horizontalSizeClass == .regular || geo.size.width >= 600
            ScrollView {
                contentColumn
                    .frame(maxWidth: wide ? 520 : .infinity)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, wide ? 32 : 24)
                    .padding(.vertical, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(SightreadTheme.paper.ignoresSafeArea())
        }
        .onAppear {
            if store.isReady {
                handleReadyIfNeeded(.ready)
            } else if autoStart, !didAutoStart {
                didAutoStart = true
                store.startDownload()
            }
        }
        .onChange(of: store.state) { _, newState in
            handleReadyIfNeeded(newState)
        }
    }

    private var contentColumn: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Teach Sightreadr to read music")
                .font(.system(.title2, design: .serif).weight(.semibold))
                .foregroundStyle(SightreadTheme.ink)
                .fixedSize(horizontal: false, vertical: true)

            Text(
                "A one-time download of \(formattedBytes(totalBytes)) brings recognition onto this device. After that, reading works fully offline."
            )
            .font(.body)
            .foregroundStyle(SightreadTheme.ink.opacity(0.85))
            .fixedSize(horizontal: false, vertical: true)

            Text("Excluded from iCloud backup.")
                .font(.caption)
                .foregroundStyle(.secondary)

            stateSection
                .padding(.top, 8)

            Spacer(minLength: 24)

            Text("Recognition models by homr (AGPL-3.0)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private var stateSection: some View {
        switch store.state {
        case .notDownloaded:
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    store.startDownload()
                } label: {
                    Text("Download \(formattedBytes(totalBytes))")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(SightreadTheme.accent)

                Button("Not now") {
                    onDismiss()
                }
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
            }

        case .downloading(let progress, let total):
            VStack(alignment: .leading, spacing: 12) {
                ProgressView(value: Double(progress), total: Double(max(total, 1)))
                    .tint(SightreadTheme.accent)
                    .progressViewStyle(.linear)

                Text("\(formattedBytes(progress)) of \(formattedBytes(total))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)

                Button("Pause") {
                    store.cancelDownload()
                }
                .font(.body)
                .foregroundStyle(SightreadTheme.accent)
            }

        case .verifying:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(SightreadTheme.accent)
                Text("Checking files…")
                    .font(.body)
                    .foregroundStyle(SightreadTheme.ink)
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 12) {
                Text(plainFailureMessage(message))
                    .font(.body)
                    .foregroundStyle(SightreadTheme.ink)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    store.startDownload()
                } label: {
                    Text("Try again")
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(SightreadTheme.accent)

                Button("Not now") {
                    onDismiss()
                }
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
            }

        case .ready:
            Text("Ready")
                .font(.system(.title3, design: .serif).weight(.semibold))
                .foregroundStyle(SightreadTheme.accent)
        }
    }

    private func handleReadyIfNeeded(_ state: OMRModelStore.State) {
        guard case .ready = state, !didAnnounceReady else { return }
        didAnnounceReady = true
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            onReady()
        }
    }

    private func formattedBytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useMB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        return formatter.string(fromByteCount: bytes)
    }

    private func plainFailureMessage(_ raw: String) -> String {
        if raw.localizedCaseInsensitiveContains("SHA-256")
            || raw.localizedCaseInsensitiveContains("unexpected size")
        {
            return "The downloaded files didn’t check out. Please try again."
        }
        if raw.localizedCaseInsensitiveContains("offline")
            || raw.localizedCaseInsensitiveContains("network")
            || raw.localizedCaseInsensitiveContains("internet")
            || raw.localizedCaseInsensitiveContains("timed out")
        {
            return "The download couldn’t finish. Check your connection and try again."
        }
        return "The download couldn’t finish. Please try again."
    }
}
