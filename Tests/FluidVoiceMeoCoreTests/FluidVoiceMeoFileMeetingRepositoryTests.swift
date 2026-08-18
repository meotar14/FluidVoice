#if SWIFT_PACKAGE
@testable import FluidVoiceMeoCore
#else
@testable import FluidVoice_Debug
#endif
import Foundation
import Testing

struct FluidVoiceMeoFileMeetingRepositoryTests {
    @Test func importCopiesSourceAndPersistsValidatedDocument() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)

        let document = try await repository.importMedia(at: fixture.sourceURL, title: "Porada")
        let loaded = try await repository.loadDocument(id: document.meeting.id)
        let mediaURL = await repository.meetingDirectoryURL(for: document.meeting.id)
            .appending(path: "media/original.m4a")

        #expect(loaded == document)
        #expect(document.meeting.source.sha256 == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        #expect(try Data(contentsOf: mediaURL) == Data("hello".utf8))
        #expect(try self.permissions(of: mediaURL) == 0o600)
        #expect(try self.permissions(of: mediaURL.deletingLastPathComponent()) == 0o700)
    }

    @Test func duplicateImportReusesExistingMeeting() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)

        let first = try await repository.importMedia(at: fixture.sourceURL, title: "Prvý názov")
        let second = try await repository.importMedia(at: fixture.sourceURL, title: "Druhý názov")
        let documents = try await repository.listDocuments()

        #expect(second.meeting.id == first.meeting.id)
        #expect(documents.count == 1)
    }

    @Test func savePersistsRawTranscriptWithoutReplacingMedia() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)
        let imported = try await repository.importMedia(at: fixture.sourceURL, title: "Porada")
        let artifact = FluidVoiceMeoTranscriptArtifact(
            meetingID: imported.meeting.id,
            kind: .raw,
            provenance: FluidVoiceMeoTranscriptionProvenance(
                engine: "transcribe.cpp",
                engineVersion: "0.1.2",
                model: "whisper-large",
                language: "sk",
                sourceSHA256: imported.meeting.source.sha256
            ),
            segments: [
                FluidVoiceMeoTranscriptSegment(
                    index: 0,
                    startMilliseconds: 0,
                    endMilliseconds: 1000,
                    text: "Dobrý deň."
                ),
            ]
        )
        let updated = try FluidVoiceMeoDocument(meeting: imported.meeting, transcripts: [artifact])

        try await repository.save(updated)

        #expect(try await repository.loadDocument(id: imported.meeting.id) == updated)
    }

    @Test func prepareRemovesInterruptedStagingDirectory() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let staleURL = fixture.storageURL.appending(path: ".staging-dead-import")
        try FileManager.default.createDirectory(at: staleURL, withIntermediateDirectories: true)
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)

        try await repository.prepare()

        #expect(!FileManager.default.fileExists(atPath: staleURL.path))
    }

    @Test func importRejectsSymbolicLink() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let linkURL = fixture.rootURL.appending(path: "linked.m4a")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: fixture.sourceURL)
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)

        await #expect(throws: FluidVoiceMeoStorageError.sourceIsNotRegularFile) {
            try await repository.importMedia(at: linkURL, title: "Porada")
        }
    }

    @Test func storedMediaURLResolvesTheStoredOriginalFile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)
        let document = try await repository.importMedia(at: fixture.sourceURL, title: "Porada")

        let mediaURL = try await repository.storedMediaURL(for: document)

        #expect(mediaURL.lastPathComponent == "original.m4a")
        #expect(try Data(contentsOf: mediaURL) == Data("hello".utf8))
    }

    @Test func storedMediaURLThrowsWhenStoredFileIsMissing() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)
        let document = try await repository.importMedia(at: fixture.sourceURL, title: "Porada")
        try FileManager.default.removeItem(at: try await repository.storedMediaURL(for: document))

        await #expect(throws: FluidVoiceMeoStorageError.mediaNotFound(document.meeting.id)) {
            try await repository.storedMediaURL(for: document)
        }
    }

    @Test func storedMediaURLRejectsNonRegularStoredFile() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)
        let document = try await repository.importMedia(at: fixture.sourceURL, title: "Porada")
        let mediaURL = try await repository.storedMediaURL(for: document)
        try FileManager.default.removeItem(at: mediaURL)
        try FileManager.default.createSymbolicLink(at: mediaURL, withDestinationURL: fixture.sourceURL)

        await #expect(throws: FluidVoiceMeoStorageError.mediaIsNotRegularFile(document.meeting.id)) {
            try await repository.storedMediaURL(for: document)
        }
    }

    private func permissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? Int) & 0o777
    }
}

private struct Fixture {
    let rootURL: URL
    let storageURL: URL
    let sourceURL: URL

    init() throws {
        self.rootURL = FileManager.default.temporaryDirectory
            .appending(path: "FluidVoiceMeoStorageTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        self.storageURL = self.rootURL.appending(path: "store", directoryHint: .isDirectory)
        self.sourceURL = self.rootURL.appending(path: "meeting.m4a")
        try FileManager.default.createDirectory(at: self.rootURL, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: self.sourceURL)
    }

    func remove() {
        try? FileManager.default.removeItem(at: self.rootURL)
    }
}
