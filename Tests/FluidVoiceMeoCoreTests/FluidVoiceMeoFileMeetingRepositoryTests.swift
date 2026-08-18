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

    // MARK: - Meeting deletion safety

    @Test func deleteMeetingRemovesDocumentAndManagedMedia() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)
        let imported = try await repository.importMedia(at: fixture.sourceURL, title: "Porada")
        let meetingDir = await repository.meetingDirectoryURL(for: imported.meeting.id)
        let documentURL = meetingDir.appending(path: FluidVoiceMeoFileMeetingRepository.documentFileName)
        let mediaURL = meetingDir.appending(path: "media/original.m4a")

        try await repository.deleteMeeting(id: imported.meeting.id)

        #expect(FileManager.default.fileExists(atPath: documentURL.path) == false)
        #expect(FileManager.default.fileExists(atPath: mediaURL.path) == false)
        #expect(FileManager.default.fileExists(atPath: meetingDir.path) == false)
        #expect(try await repository.listDocuments().isEmpty)
    }

    @Test func deleteMeetingDoesNotAffectOtherMeetings() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)
        // Distinct source files create distinct meetings (same-source imports
        // dedupe to one meeting).
        try await repository.prepare()
        let otherSource = fixture.storageURL.appending(path: "other-source.m4a")
        try Data("other".utf8).write(to: otherSource)
        let first = try await repository.importMedia(at: fixture.sourceURL, title: "Prvá")
        let other = try await repository.importMedia(at: otherSource, title: "Iná")
        #expect(first.meeting.id != other.meeting.id)

        try await repository.deleteMeeting(id: first.meeting.id)

        let remaining = try await repository.listDocuments()
        #expect(remaining.map { $0.meeting.id } == [other.meeting.id])
        #expect(FileManager.default.fileExists(atPath: fixture.sourceURL.path))
    }

    @Test func deleteNonexistentMeetingIsSafeNoOp() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)

        try await repository.deleteMeeting(id: UUID())

        #expect(try await repository.listDocuments().isEmpty)
    }

    @Test func deleteMeetingNeverFollowsSymlinkedMediaOutOfStore() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)
        let imported = try await repository.importMedia(at: fixture.sourceURL, title: "Porada")
        let meetingDir = await repository.meetingDirectoryURL(for: imported.meeting.id)
        let mediaDir = meetingDir.appending(path: "media")

        // Replace the managed media directory with a symlink pointing outside
        // the store, containing a precious file.
        let outsideDir = fixture.storageURL.deletingLastPathComponent().appending(path: "outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        let precious = outsideDir.appending(path: "precious.txt")
        try Data("keep me".utf8).write(to: precious)
        defer { try? FileManager.default.removeItem(at: outsideDir) }
        try FileManager.default.removeItem(at: mediaDir)
        try FileManager.default.createSymbolicLink(at: mediaDir, withDestinationURL: outsideDir)

        try await repository.deleteMeeting(id: imported.meeting.id)

        // The link (not its target) must be removed; the outside file survives.
        #expect(FileManager.default.fileExists(atPath: mediaDir.path) == false)
        #expect(FileManager.default.fileExists(atPath: precious.path) == true)
        #expect(try String(contentsOf: precious, encoding: .utf8) == "keep me")
    }

    @Test func deleteMeetingLeavesOriginalImportSourceUntouched() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storageURL)
        let imported = try await repository.importMedia(at: fixture.sourceURL, title: "Porada")

        try await repository.deleteMeeting(id: imported.meeting.id)

        #expect(FileManager.default.fileExists(atPath: fixture.sourceURL.path) == true)
        #expect(try Data(contentsOf: fixture.sourceURL) == Data("hello".utf8))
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
