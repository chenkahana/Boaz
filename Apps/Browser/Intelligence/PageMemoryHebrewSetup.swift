import BoazKit
import Foundation
import Observation
import SwiftUI

/// Shared local lifecycle for the Mac and iPhone. Downloads on the first submitted Hebrew Ask (outside
/// Incognito) or from Page Memory settings. No download at launch; cached assets load without a connection.
@MainActor @Observable
final class PageMemoryHebrewSetup {
    static let shared = PageMemoryHebrewSetup()
    // Set to the exact download URL GitHub returns for the separate non-latest model asset, before rollout.
    // Keeping this nil until publication prevents a staged branch from fetching an unverified asset.
    private static let releaseAsset: URL? = nil
    static var offered: Bool { releaseAsset != nil }

    enum Status: Equatable { case notInstalled, settingUp, indexing, ready, failed }
    private(set) var status: Status = .notInstalled
    @ObservationIgnored private var installer: Task<Void, Never>?
    @ObservationIgnored private var backfill: Task<Void, Never>?
    @ObservationIgnored private var model: CoreMLPageMemoryEmbedding?
    @ObservationIgnored private var finishedMigration = false

    static func containsHebrew(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0590...0x05FF).contains($0.value) && CharacterSet.letters.contains($0) }
    }

    func setup(retrieval: PageMemoryRetrieval, downloadIfNeeded: Bool, retry: Bool = false,
               enabled: @escaping @MainActor () -> Bool) {
        guard enabled(), Self.offered else { return }
        if let model {
            Task {
                await retrieval.attachSemanticModel(model)
                startMigration(retrieval, enabled: enabled)
            }
            return
        }
        guard installer == nil, retry || status != .failed else { return }
        guard let applicationSupport = try? FileManager.default.url(for: .applicationSupportDirectory,
                                                                     in: .userDomainMask, appropriateFor: nil,
                                                                     create: true) else { return }
        let cache = applicationSupport.appendingPathComponent("Boaz/PageMemoryModels/\(PageMemoryModelDownload.version)",
                                                               isDirectory: true)
        let installed = PageMemoryModelDownload.isInstalled(in: cache)
        guard installed || downloadIfNeeded else { return }
        let forceRepair = retry && status == .failed
        status = .settingUp
        installer = Task {
            defer { installer = nil }
            do {
                if (!installed || forceRepair), let asset = Self.releaseAsset {
                    try await PageMemoryModelDownload.install(from: asset, in: cache, forceRepair: forceRepair)
                }
                let encoder = try await PageMemoryModelDownload.load(from: cache)
                model = encoder
                status = .indexing
                guard enabled() else { return }
                await retrieval.attachSemanticModel(encoder)
                startMigration(retrieval, enabled: enabled)
            } catch {
                status = Task.isCancelled ? .notInstalled : .failed
            }
        }
    }

    private func startMigration(_ retrieval: PageMemoryRetrieval, enabled: @escaping @MainActor () -> Bool) {
        guard !finishedMigration, backfill == nil else { return }
        backfill = Task(priority: .utility) {
            defer { backfill = nil }
            do {
                var cursor = PageMemorySemanticBackfill.Cursor()
                while enabled() {
                    try Task.checkCancellation()
                    guard let next = try await retrieval.backfillSemanticVectors(after: cursor) else {
                        finishedMigration = true
                        status = .ready
                        return
                    }
                    cursor = next
                    try await Task.sleep(for: .milliseconds(350))
                }
            } catch {
                // Keep successfully versioned rows. A new enabled foreground session can resume the rest.
            }
        }
    }

    /// Page Memory too should go idle while the user turns it off or the iPhone backgrounds.
    func pauseMigration() { backfill?.cancel() }
}

struct PageMemoryHebrewDownloadRow: View {
    let enabled: Bool
    let start: () -> Void
    private let setup = PageMemoryHebrewSetup.shared

    var body: some View {
        if PageMemoryHebrewSetup.offered {
            LabeledContent("Hebrew Search") {
                switch setup.status {
                case .notInstalled:
                    Button("Download (73 MB)", action: start).disabled(!enabled)
                case .settingUp:
                    Text("Setting up…").foregroundStyle(.secondary)
                case .indexing:
                    Text("Indexing Saved Pages…").foregroundStyle(.secondary)
                case .ready:
                    Text("Ready Offline").foregroundStyle(.secondary)
                case .failed:
                    Button("Retry on Wi-Fi", action: start).disabled(!enabled)
                }
            }
            .accessibilityIdentifier("pageMemory.hebrewSearch")
        }
    }
}
