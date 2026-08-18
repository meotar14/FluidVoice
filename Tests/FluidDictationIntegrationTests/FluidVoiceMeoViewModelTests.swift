@testable import FluidVoice_Debug
import Foundation
import Testing

/// Deterministic fake engine for pipeline tests. Records every request so
/// tests can prove the stored media URL reaches the engine, and either returns
/// a fixed transcript or throws a configured error.
@MainActor
private final class StubMeetingTranscriptionEngine: MeetingTranscriptionEngine {
    let capabilities = MeetingTranscriptionCapabilities(
        supportsSegmentTimestamps: true,
        supportsLanguageHint: false
    )

    var result: MeetingTranscript
    var error: Error?
    private(set) var requests: [MeetingTranscriptionRequest] = []

    init(result: MeetingTranscript, error: Error? = nil) {
        self.result = result
        self.error = error
    }

    func transcribe(_ request: MeetingTranscriptionRequest) async throws -> MeetingTranscript {
        self.requests.append(request)
        if let error {
            throw error
        }
        return self.result
    }
}

private struct StubFailure: LocalizedError {
    let message: String
    var errorDescription: String? { self.message }
}

@MainActor
struct FluidVoiceMeoViewModelTests {
    @Test func importedMeetingSurvivesViewModelReload() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "FluidVoiceMeoViewModelTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let sourceURL = rootURL.appending(path: "porada.m4a")
        try Data("audio fixture".utf8).write(to: sourceURL)
        let repository = FluidVoiceMeoFileMeetingRepository(
            rootURL: rootURL.appending(path: "store", directoryHint: .isDirectory)
        )
        let firstModel = FluidVoiceMeoViewModel(repository: repository)

        await firstModel.importMedia(at: sourceURL)

        let importedID = try #require(firstModel.selectedMeetingID)
        let reloadedModel = FluidVoiceMeoViewModel(repository: repository)
        await reloadedModel.load()
        #expect(reloadedModel.documents.count == 1)
        #expect(reloadedModel.selectedMeetingID == importedID)
        #expect(reloadedModel.selectedDocument?.meeting.title == "porada")
    }

    @Test func transcribeFeedsStoredMediaToEngineAndPersistsRawArtifact() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let engine = StubMeetingTranscriptionEngine(
            result: Self.sampleTranscript()
        )
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let model = FluidVoiceMeoViewModel(repository: repository, engine: engine, model: "whisper-large-v3-Q8_0.gguf")
        await model.importMedia(at: fixture.sourceURL)

        await model.transcribeSelectedMeeting()

        #expect(engine.requests.count == 1)
        let request = try #require(engine.requests.first)
        let importedID = try #require(model.selectedDocument?.meeting.id)
        let expectedMediaURL = await repository.meetingDirectoryURL(for: importedID)
            .appending(path: "media/original.m4a")
        #expect(request.sourceURL == expectedMediaURL)
        #expect(request.model == "whisper-large-v3-Q8_0.gguf")
        #expect(request.language == "")

        let document = try #require(model.selectedDocument)
        #expect(document.transcripts.count == 1)
        #expect(document.transcripts[0].kind == .raw)

        let reloaded = try await repository.loadDocument(id: importedID)
        #expect(reloaded.transcripts.count == 1)
        #expect(reloaded.transcripts[0].kind == .raw)
    }

    @Test func transcribePreservesSegmentIDsTimestampsAndMetadata() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let segmentA = MeetingTranscriptSegment(
            id: try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111")),
            startMilliseconds: 0,
            endMilliseconds: 1_250,
            text: "Dobrý deň."
        )
        let segmentB = MeetingTranscriptSegment(
            id: try #require(UUID(uuidString: "22222222-2222-2222-2222-222222222222")),
            startMilliseconds: 1_250,
            endMilliseconds: 3_500,
            text: "Poďme na vec."
        )
        let engine = StubMeetingTranscriptionEngine(
            result: MeetingTranscript(
                language: "sk",
                detectedLanguage: "sk",
                segments: [segmentA, segmentB],
                backend: MeetingTranscriptBackendMetadata(
                    engine: "Stub Engine",
                    engineVersion: "0.1.2",
                    model: "whisper-large-v3-Q8_0.gguf"
                )
            )
        )
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let model = FluidVoiceMeoViewModel(repository: repository, engine: engine, model: "whisper-large-v3-Q8_0.gguf")
        await model.importMedia(at: fixture.sourceURL)

        await model.transcribeSelectedMeeting()

        let artifact = try #require(model.selectedDocument?.transcripts.first)
        #expect(artifact.segments.count == 2)
        #expect(artifact.segments[0].id == segmentA.id)
        #expect(artifact.segments[0].index == 0)
        #expect(artifact.segments[0].startMilliseconds == 0)
        #expect(artifact.segments[0].endMilliseconds == 1_250)
        #expect(artifact.segments[0].text == "Dobrý deň.")
        #expect(artifact.segments[1].id == segmentB.id)
        #expect(artifact.segments[1].index == 1)
        #expect(artifact.segments[1].startMilliseconds == 1_250)
        #expect(artifact.segments[1].endMilliseconds == 3_500)

        let sourceSHA256 = try #require(model.selectedDocument?.meeting.source.sha256)
        #expect(artifact.provenance.engine == "Stub Engine")
        #expect(artifact.provenance.engineVersion == "0.1.2")
        #expect(artifact.provenance.model == "whisper-large-v3-Q8_0.gguf")
        #expect(artifact.provenance.language == "sk")
        #expect(artifact.provenance.sourceSHA256 == sourceSHA256)
    }

    @Test func transcribePersistsDetectedLanguageWhenNoPinIsGiven() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let engine = StubMeetingTranscriptionEngine(
            result: MeetingTranscript(
                language: "",
                detectedLanguage: "sk",
                segments: [MeetingTranscriptSegment(startMilliseconds: 0, endMilliseconds: 1_000, text: "Ahoj.")],
                backend: MeetingTranscriptBackendMetadata(engine: "Stub Engine", engineVersion: nil, model: "m")
            )
        )
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let model = FluidVoiceMeoViewModel(repository: repository, engine: engine, language: "")
        await model.importMedia(at: fixture.sourceURL)

        await model.transcribeSelectedMeeting()

        #expect(model.selectedDocument?.transcripts.first?.provenance.language == "sk")
    }

    @Test func failedTranscriptionDoesNotPersistAnArtifact() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let engine = StubMeetingTranscriptionEngine(
            result: Self.sampleTranscript(),
            error: StubFailure(message: "model exploded")
        )
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let model = FluidVoiceMeoViewModel(repository: repository, engine: engine, model: "m")
        await model.importMedia(at: fixture.sourceURL)

        await model.transcribeSelectedMeeting()

        #expect(model.errorMessage == "model exploded")
        #expect(model.selectedDocument?.transcripts.isEmpty == true)
        #expect(engine.requests.count == 1)
        let importedID = try #require(model.selectedMeetingID)
        let reloaded = try await repository.loadDocument(id: importedID)
        #expect(reloaded.transcripts.isEmpty)

        // A later successful run must still work: nothing was corrupted.
        engine.error = nil
        model.errorMessage = nil
        await model.transcribeSelectedMeeting()
        #expect(model.selectedDocument?.transcripts.count == 1)
        #expect(model.errorMessage == nil)
    }

    @Test func preventsDuplicateRawTranscriptionRuns() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let engine = StubMeetingTranscriptionEngine(result: Self.sampleTranscript())
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let model = FluidVoiceMeoViewModel(repository: repository, engine: engine, model: "m")
        await model.importMedia(at: fixture.sourceURL)

        await model.transcribeSelectedMeeting()
        #expect(engine.requests.count == 1)
        #expect(model.selectedDocument?.transcripts.count == 1)

        await model.transcribeSelectedMeeting()

        #expect(engine.requests.count == 1)
        #expect(model.selectedDocument?.transcripts.count == 1)
        #expect(model.errorMessage == "This meeting already has a raw transcript.")
    }

    private static func makeFixture() throws -> (rootURL: URL, storeURL: URL, sourceURL: URL) {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "FluidVoiceMeoViewModelTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let sourceURL = rootURL.appending(path: "porada.m4a")
        try Data("audio fixture".utf8).write(to: sourceURL)
        return (
            rootURL,
            rootURL.appending(path: "store", directoryHint: .isDirectory),
            sourceURL
        )
    }

    private static func sampleTranscript() -> MeetingTranscript {
        MeetingTranscript(
            language: "sk",
            segments: [
                MeetingTranscriptSegment(startMilliseconds: 0, endMilliseconds: 1_000, text: "Ahoj."),
            ],
            backend: MeetingTranscriptBackendMetadata(engine: "Stub Engine", engineVersion: nil, model: "m")
        )
    }
}
