import Foundation
import Testing
import ZIPFoundation
@testable import BoazKit

@Suite("Optional Hebrew model assets")
struct PageMemoryModelDownloadTests {
    @Test func extractsExactlyTheDeclaredFiles() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let archiveURL = root.appendingPathComponent("fixture.zip")
        try zip(archiveURL, entries: [("a/b.txt", .file, Data("test".utf8)), ("notice.txt", .file, Data("hi".utf8))])
        let output = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        try PageMemoryModelDownload.unpack(archiveURL, into: output, expected: ["a/b.txt": 4, "notice.txt": 2])
        #expect(try Data(contentsOf: output.appendingPathComponent("a/b.txt")) == Data("test".utf8))
        #expect(try Data(contentsOf: output.appendingPathComponent("notice.txt")) == Data("hi".utf8))
    }

    @Test func rejectsArchivePathEscapesSymlinksExtrasAndWrongSizeBeforeExtracting() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data("test".utf8)
        let examples: [[(String, Entry.EntryType, Data)]] = [
            [("../model.txt", .file, payload)],
            [("model.txt", .symlink, payload)],
            [("model.txt", .file, payload), ("extra.txt", .file, payload)],
            [("model.txt", .file, Data("different length".utf8))],
        ]
        for (index, entries) in examples.enumerated() {
            let archiveURL = root.appendingPathComponent("rejected-\(index).zip")
            let output = root.appendingPathComponent("output-\(index)", isDirectory: true)
            try zip(archiveURL, entries: entries)
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
            #expect(throws: PageMemoryModelDownload.AssetError.self) {
                try PageMemoryModelDownload.unpack(archiveURL, into: output, expected: ["model.txt": 4])
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
        }
    }

    @Test func badDownloadDoesNotLeaveAModelOrMarker() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let archive = root.appendingPathComponent("bad.zip")
        try Data("not a zip".utf8).write(to: archive)
        let installed = root.appendingPathComponent("installed", isDirectory: true)
        #expect(throws: PageMemoryModelDownload.AssetError.self) {
            try PageMemoryModelDownload.installArchive(at: archive, in: installed)
        }
        #expect(!PageMemoryModelDownload.isInstalled(in: installed))
        #expect(!FileManager.default.fileExists(atPath: installed.path))
    }

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func zip(_ url: URL, entries: [(String, Entry.EntryType, Data)]) throws {
        let archive = try Archive(url: url, accessMode: .create)
        for (path, type, bytes) in entries {
            try archive.addEntry(with: path, type: type, uncompressedSize: Int64(bytes.count), provider: { offset, length in
                bytes.subdata(in: Int(offset)..<Int(offset) + length)
            })
        }
    }
}
