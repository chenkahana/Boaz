import CoreML
import CryptoKit
import Foundation
import Tokenizers
import ZIPFoundation

/// The model is never in the app bundle. The versioned Boaz asset is verified before use; the request has no
/// page, query, account, token or device id in it.
public enum PageMemoryModelDownload {
    public static let version = "minilm-q8-v1"
    public static let releaseAsset = URL(string: "https://github.com/chenkahana/Boaz/releases/download/page-memory-minilm-v1/boaz-hebrew-search-minilm-v1.zip")!
    public static let archiveBytes = 73_425_861
    public static let archiveSHA256 = "6c5c5728c2d124e20619d1d1028662196dcda56dc21884d7287c2712e179fe60"
    static let expectedFiles: [String: UInt64] = [
        "PageMemoryMiniLM.mlpackage/Manifest.json": 443,
        "PageMemoryMiniLM.mlpackage/Data/com.apple.CoreML/model.mlmodel": 152_945,
        "PageMemoryMiniLM.mlpackage/Data/com.apple.CoreML/weights/weight.bin": 117_480_192,
        "tokenizer.json": 9_081_518,
        "tokenizer_config.json": 485,
        "UPSTREAM_MODEL.md": 3_888,
        "LICENSE.txt": 11_358,
    ]

    public enum AssetError: Error {
        case invalidURL, downloadFailed, integrity, invalidArchive, missingModel
    }

    private struct DownloadRedirects: Sendable {
        static let allowedHosts: Set<String> = ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
        static func allows(_ url: URL?) -> Bool {
            guard let url, url.scheme == "https", let host = url.host, allowedHosts.contains(host),
                  url.user == nil, url.password == nil, url.port == nil else { return false }
            return true
        }
    }

    private final class Delegate: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(DownloadRedirects.allows(request.url) ? request : nil)
        }
    }

    public static func isInstalled(in directory: URL) -> Bool {
        let url = directory.appendingPathComponent("archive.sha256")
        return (try? String(contentsOf: url, encoding: .utf8)) == archiveSHA256
    }

    public static func install(in directory: URL, forceRepair: Bool = false) async throws {
        let asset = releaseAsset
        // Only the product-owned, versioned release path is accepted as the starting point for the download.
        guard DownloadRedirects.allows(asset), asset.host == "github.com", asset.query == nil, asset.fragment == nil,
              asset.path.hasPrefix("/chenkahana/Boaz/releases/download/"),
              asset.lastPathComponent == "boaz-hebrew-search-minilm-v1.zip" else { throw AssetError.invalidURL }
        if isInstalled(in: directory), !forceRepair { return }
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        // Do not silently consume cellular/hotspot or Low Data Mode bandwidth for the optional model.
        config.allowsCellularAccess = false
        config.allowsConstrainedNetworkAccess = false
        config.allowsExpensiveNetworkAccess = false
        config.timeoutIntervalForRequest = 45
        config.timeoutIntervalForResource = 600
        let session = URLSession(configuration: config, delegate: Delegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (download, response) = try await session.download(from: asset)
        defer { try? FileManager.default.removeItem(at: download) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, DownloadRedirects.allows(response.url) else {
            throw AssetError.downloadFailed
        }
        let worker = Task.detached(priority: .utility) { try installArchive(at: download, in: directory) }
        try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
    }

    /// Both the production download and an isolated native package proof go through this path.
    public static func installArchive(at download: URL, in directory: URL) throws {
        try Task.checkCancellation()
        guard (try download.resourceValues(forKeys: [.fileSizeKey]).fileSize) == archiveBytes,
              try sha256(download) == archiveSHA256 else { throw AssetError.integrity }
        let fm = FileManager.default
        let parent = directory.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        var scratch = parent.appendingPathComponent(".model-staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: scratch) }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try scratch.setResourceValues(values)
        try unpack(download, into: scratch, expected: expectedFiles)
        try Task.checkCancellation()
        let model = scratch.appendingPathComponent("PageMemoryMiniLM.mlpackage")
        let compiled = try MLModel.compileModel(at: model)
        defer { try? fm.removeItem(at: compiled) }
        try fm.moveItem(at: compiled, to: scratch.appendingPathComponent("PageMemoryMiniLM.mlmodelc"))
        try fm.removeItem(at: model)
        try archiveSHA256.write(to: scratch.appendingPathComponent("archive.sha256"), atomically: true, encoding: .utf8)
        try Task.checkCancellation()
        if fm.fileExists(atPath: directory.path) {
            _ = try fm.replaceItemAt(directory, withItemAt: scratch)
        } else {
            try fm.moveItem(at: scratch, to: directory)
        }
    }

    public static func load(from directory: URL) async throws -> CoreMLPageMemoryEmbedding {
        guard isInstalled(in: directory) else { throw AssetError.missingModel }
        let tokenizer = try await AutoTokenizer.from(modelFolder: directory, strict: true)
        return try CoreMLPageMemoryEmbedding(compiledModel: directory.appendingPathComponent("PageMemoryMiniLM.mlmodelc"),
                                            version: version, tokenizer: { tokenizer.encode(text: $0) },
                                            calibration: { cosine in
            // Broad relatedness is not enough to add a page to Ask. Keep exact word matches and legacy English
            // ranking as independent candidates, with a conservative floor on purely multilingual evidence.
            guard cosine >= 0.50 else { return 0 }
            return min(1, Double(cosine) * 1.35)
        })
    }

    static func unpack(_ archiveURL: URL, into emptyDirectory: URL, expected: [String: UInt64]) throws {
        let archive = try Archive(url: archiveURL, accessMode: .read)
        let entries = Array(archive)
        var seen: Set<String> = []
        guard entries.count == expected.count, entries.allSatisfy({ entry in
            entry.type == .file && expected[entry.path] == entry.uncompressedSize && seen.insert(entry.path).inserted
        }) else { throw AssetError.invalidArchive }
        // Only the exact manifest paths above are allowed, never arbitrary archive paths. The destination is freshly
        // created; directories, symlinks, duplicates and extra file entries have already been rejected.
        for entry in entries {
            try Task.checkCancellation()
            let destination = emptyDirectory.appendingPathComponent(entry.path)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = try archive.extract(entry, to: destination)
        }
    }

    private static func sha256(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hasher = SHA256()
        while let block = try file.read(upToCount: 1_048_576), !block.isEmpty {
            try Task.checkCancellation()
            hasher.update(data: block)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
