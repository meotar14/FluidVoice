#if SWIFT_PACKAGE
@testable import FluidVoiceMeoCore
#else
@testable import FluidVoice_Debug
#endif
import Foundation
import Testing

/// Step 8 privacy gate: the meeting store is local-only by default, uses
/// restrictive filesystem permissions, keeps no transcript request-body logs
/// on disk, and the intelligence provider can never target a cloud endpoint.
struct FluidVoiceMeoPrivacyTests {
    private let sourceHash = String(repeating: "a", count: 64)

    private func makeFixture() throws -> (root: URL, store: URL, source: URL) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "privacy-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = root.appending(path: "store", directoryHint: .isDirectory)
        let source = root.appending(path: "porada.m4a")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: source)
        return (root, store, source)
    }

    @Test func storedArtifactsUseRestrictivePermissions() async throws {
        let fixture = try self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.store)
        try await repository.prepare()
        let document = try await repository.importMedia(at: fixture.source, title: "Porada")
        let raw = FluidVoiceMeoTranscriptArtifact(
            meetingID: document.meeting.id,
            kind: .raw,
            provenance: FluidVoiceMeoTranscriptionProvenance(
                engine: "Whisper (Universal)",
                engineVersion: nil,
                model: "whisper-large-v3-Q8_0.gguf",
                language: "sk",
                sourceSHA256: document.meeting.source.sha256
            ),
            segments: [
                FluidVoiceMeoTranscriptSegment(
                    index: 0,
                    startMilliseconds: 0,
                    endMilliseconds: 1_000,
                    text: "Ahoj."
                ),
            ]
        )
        try await repository.save(
            try FluidVoiceMeoDocument(meeting: document.meeting, transcripts: [raw])
        )

        let meetingDir = try await repository.meetingDirectoryURL(for: document.meeting.id)
        let attributes = try FileManager.default.attributesOfItem(atPath: meetingDir.path)
        let directoryPermissions = try #require(attributes[.posixPermissions] as? NSNumber).uint16Value
        #expect(directoryPermissions & 0o777 == 0o700)

        let documentURL = meetingDir.appending(path: "document.json")
        let documentAttributes = try FileManager.default.attributesOfItem(atPath: documentURL.path)
        let documentPermissions = try #require(documentAttributes[.posixPermissions] as? NSNumber).uint16Value
        #expect(documentPermissions & 0o777 == 0o600)

        let mediaURL = try await repository.storedMediaURL(for: document)
        let mediaAttributes = try FileManager.default.attributesOfItem(atPath: mediaURL.path)
        let mediaPermissions = try #require(mediaAttributes[.posixPermissions] as? NSNumber).uint16Value
        #expect(mediaPermissions & 0o777 == 0o600)
    }

    @Test func meetingStoreContainsOnlyDocumentAndMedia() async throws {
        let fixture = try self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.store)
        try await repository.prepare()
        let document = try await repository.importMedia(at: fixture.source, title: "Porada")

        let meetingDir = try await repository.meetingDirectoryURL(for: document.meeting.id)
        let contents = try FileManager.default.contentsOfDirectory(atPath: meetingDir.path).sorted()
        let mediaDir = meetingDir.appending(path: "media", directoryHint: .isDirectory)
        let mediaContents = try FileManager.default.contentsOfDirectory(atPath: mediaDir.path).sorted()

        // No transcript request-body logs, no temp files: only the auditable
        // document and the stored original media.
        #expect(contents == ["document.json", "media"])
        #expect(mediaContents.count == 1)
        #expect(mediaContents[0].hasPrefix("original."))
    }

    @Test func intelligenceProviderRejectsCloudEndpoints() throws {
        let cloud = try #require(URL(string: "https://api.openai.com"))
        let ollamaCloud = try #require(URL(string: "https://ollama.com"))

        #expect(throws: MeetingIntelligenceError.nonLoopbackEndpoint) {
            _ = try OllamaMeetingIntelligenceProvider(baseURL: cloud)
        }
        #expect(throws: MeetingIntelligenceError.nonLoopbackEndpoint) {
            _ = try OllamaMeetingIntelligenceProvider(baseURL: ollamaCloud)
        }
    }

    @Test func intelligenceRequestNeverContainsAudioData() throws {
        let segment = FluidVoiceMeoTranscriptSegment(
            index: 0,
            startMilliseconds: 0,
            endMilliseconds: 1_000,
            text: "Dohoda."
        )
        let request = MeetingIntelligenceRequest(
            meetingID: UUID(),
            segments: [segment],
            language: "sk",
            model: "qwen3.8:27b-mlx"
        )
        let payload = try OllamaMeetingIntelligenceProvider.buildPayload(request: request, model: "qwen3.8:27b-mlx")
        let serialized = String(data: payload, encoding: .utf8) ?? ""

        #expect(!serialized.lowercased().contains("audio"))
        #expect(!serialized.lowercased().contains("base64"))
        #expect(!serialized.lowercased().contains("wav"))
    }
}
