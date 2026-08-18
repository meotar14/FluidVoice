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

/// Deterministic fake diarization provider for pipeline tests. Records every
/// call so tests can prove the stored media URL reaches the provider, and can
/// block on its first call to exercise the duplicate-concurrency guard.
@MainActor
private final class StubDiarizationProvider: MeetingDiarizationProvider {
    var result: [FluidVoiceMeoSpeakerTurn]
    var error: Error?
    var blockOnFirstCall = false
    private var continuation: CheckedContinuation<Void, Never>?
    private(set) var calls: [URL] = []

    init(result: [FluidVoiceMeoSpeakerTurn], error: Error? = nil) {
        self.result = result
        self.error = error
    }

    func diarize(fileURL: URL) async throws -> [FluidVoiceMeoSpeakerTurn] {
        self.calls.append(fileURL)
        if self.blockOnFirstCall, self.calls.count == 1 {
            await withCheckedContinuation { self.continuation = $0 }
        }
        if let error {
            throw error
        }
        return self.result
    }

    func unblock() {
        self.continuation?.resume()
        self.continuation = nil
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

    // MARK: - Step 9 diarization orchestration

    @Test func diarizeAssignsSpeakersAndPersists() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let engine = StubMeetingTranscriptionEngine(
            result: MeetingTranscript(
                language: "sk",
                segments: [
                    MeetingTranscriptSegment(startMilliseconds: 0, endMilliseconds: 4_000, text: "Začíname."),
                    MeetingTranscriptSegment(startMilliseconds: 4_000, endMilliseconds: 9_000, text: "Pokračujeme."),
                ],
                backend: MeetingTranscriptBackendMetadata(engine: "Stub Engine", engineVersion: nil, model: "m")
            )
        )
        let diarizer = StubDiarizationProvider(result: [
            FluidVoiceMeoSpeakerTurn(speakerLabel: "Speaker 1", startSeconds: 0, endSeconds: 5),
            FluidVoiceMeoSpeakerTurn(speakerLabel: "Speaker 2", startSeconds: 5, endSeconds: 9),
        ])
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let model = FluidVoiceMeoViewModel(
            repository: repository,
            engine: engine,
            diarizationProvider: diarizer,
            model: "m"
        )
        await model.importMedia(at: fixture.sourceURL)
        await model.transcribeSelectedMeeting()

        await model.diarizeSelectedMeeting()

        #expect(diarizer.calls.count == 1)
        let importedID = try #require(model.selectedMeetingID)
        let expectedMediaURL = await repository.meetingDirectoryURL(for: importedID)
            .appending(path: "media/original.m4a")
        #expect(diarizer.calls[0] == expectedMediaURL)
        let document = try #require(model.selectedDocument)
        let raw = try #require(document.transcripts.first { $0.kind == .raw })
        #expect(raw.segments[0].speakerLabel == "Speaker 1")
        #expect(raw.segments[1].speakerLabel == "Speaker 2")

        let reloaded = try await repository.loadDocument(id: importedID)
        #expect(reloaded.transcripts.first { $0.kind == .raw }?.segments[0].speakerLabel == "Speaker 1")
        #expect(model.errorMessage == nil)
    }

    @Test func diarizationFailureDoesNotPersistFakeState() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let engine = StubMeetingTranscriptionEngine(result: Self.sampleTranscript())
        let diarizer = StubDiarizationProvider(
            result: [],
            error: StubFailure(message: "no diarizer model")
        )
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let model = FluidVoiceMeoViewModel(
            repository: repository,
            engine: engine,
            diarizationProvider: diarizer,
            model: "m"
        )
        await model.importMedia(at: fixture.sourceURL)
        await model.transcribeSelectedMeeting()

        await model.diarizeSelectedMeeting()

        #expect(model.errorMessage == "Diarization failed: no diarizer model")
        let document = try #require(model.selectedDocument)
        let raw = try #require(document.transcripts.first { $0.kind == .raw })
        #expect(raw.segments.allSatisfy { $0.speakerLabel == nil })
        let importedID = try #require(model.selectedMeetingID)
        let reloaded = try await repository.loadDocument(id: importedID)
        #expect(reloaded.transcripts.first { $0.kind == .raw }?.segments.allSatisfy { $0.speakerLabel == nil } == true)

        // A later successful run must still work.
        diarizer.error = nil
        diarizer.result = [FluidVoiceMeoSpeakerTurn(speakerLabel: "Speaker 1", startSeconds: 0, endSeconds: 2)]
        model.errorMessage = nil
        await model.diarizeSelectedMeeting()
        #expect(model.selectedDocument?.transcripts.first { $0.kind == .raw }?.segments[0].speakerLabel == "Speaker 1")
    }

    @Test func diarizationNoSpeechLeavesDocumentUntouched() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let engine = StubMeetingTranscriptionEngine(result: Self.sampleTranscript())
        let diarizer = StubDiarizationProvider(result: [])
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let model = FluidVoiceMeoViewModel(
            repository: repository,
            engine: engine,
            diarizationProvider: diarizer,
            model: "m"
        )
        await model.importMedia(at: fixture.sourceURL)
        await model.transcribeSelectedMeeting()

        await model.diarizeSelectedMeeting()

        #expect(model.errorMessage == "No speakers detected in this recording; nothing was changed.")
        let document = try #require(model.selectedDocument)
        #expect(document.transcripts.first { $0.kind == .raw }?.segments[0].speakerLabel == nil)
    }

    @Test func preventsDuplicateConcurrentDiarization() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let engine = StubMeetingTranscriptionEngine(
            result: MeetingTranscript(
                language: "sk",
                segments: [MeetingTranscriptSegment(startMilliseconds: 0, endMilliseconds: 2_000, text: "Ahoj.")],
                backend: MeetingTranscriptBackendMetadata(engine: "Stub Engine", engineVersion: nil, model: "m")
            )
        )
        let diarizer = StubDiarizationProvider(result: [
            FluidVoiceMeoSpeakerTurn(speakerLabel: "Speaker 1", startSeconds: 0, endSeconds: 2),
        ])
        diarizer.blockOnFirstCall = true
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let model = FluidVoiceMeoViewModel(
            repository: repository,
            engine: engine,
            diarizationProvider: diarizer,
            model: "m"
        )
        await model.importMedia(at: fixture.sourceURL)
        await model.transcribeSelectedMeeting()

        let first = Task { await model.diarizeSelectedMeeting() }
        try? await Task.sleep(nanoseconds: 200_000_000)
        let second = Task { await model.diarizeSelectedMeeting() }
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(diarizer.calls.count == 1)

        diarizer.unblock()
        await first.value
        await second.value

        #expect(diarizer.calls.count == 1)
        #expect(model.selectedDocument?.transcripts.first { $0.kind == .raw }?.segments[0].speakerLabel == "Speaker 1")
    }

    @Test func speakerRenamePersistsAcrossReload() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let engine = StubMeetingTranscriptionEngine(
            result: MeetingTranscript(
                language: "sk",
                segments: [
                    MeetingTranscriptSegment(startMilliseconds: 0, endMilliseconds: 4_000, text: "Začíname."),
                    MeetingTranscriptSegment(startMilliseconds: 4_000, endMilliseconds: 9_000, text: "Pokračujeme."),
                ],
                backend: MeetingTranscriptBackendMetadata(engine: "Stub Engine", engineVersion: nil, model: "m")
            )
        )
        let diarizer = StubDiarizationProvider(result: [
            FluidVoiceMeoSpeakerTurn(speakerLabel: "Speaker 1", startSeconds: 0, endSeconds: 5),
            FluidVoiceMeoSpeakerTurn(speakerLabel: "Speaker 2", startSeconds: 5, endSeconds: 9),
        ])
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let model = FluidVoiceMeoViewModel(
            repository: repository,
            engine: engine,
            diarizationProvider: diarizer,
            model: "m"
        )
        await model.importMedia(at: fixture.sourceURL)
        await model.transcribeSelectedMeeting()
        await model.diarizeSelectedMeeting()

        await model.renameSpeaker("Speaker 1", to: "Laco")

        #expect(model.selectedDocument?.speakerNames["Speaker 1"] == "Laco")
        #expect(model.selectedDocument?.displayName(forSpeakerLabel: "Speaker 1") == "Laco")
        #expect(model.selectedDocument?.displayName(forSpeakerLabel: "Speaker 2") == "Speaker 2")
        let importedID = try #require(model.selectedMeetingID)
        let reloaded = try await repository.loadDocument(id: importedID)
        #expect(reloaded.speakerNames["Speaker 1"] == "Laco")
    }

    // MARK: - Real-world hardening: transcription failure + management

    @Test func emptyTranscriptIsReportedAndNothingPersisted() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let engine = StubMeetingTranscriptionEngine(
            result: MeetingTranscript(
                language: "sk",
                segments: [],
                backend: MeetingTranscriptBackendMetadata(engine: "Stub", engineVersion: nil, model: "m")
            )
        )
        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let model = FluidVoiceMeoViewModel(repository: repository, engine: engine, model: "m")
        await model.importMedia(at: fixture.sourceURL)
        await model.transcribeSelectedMeeting()

        #expect(model.errorMessage?.contains("No speech was detected") == true)
        let document = try #require(model.selectedDocument)
        #expect(document.transcripts.isEmpty)
        let importedID = try #require(model.selectedMeetingID)
        let reloaded = try await repository.loadDocument(id: importedID)
        #expect(reloaded.transcripts.isEmpty)
    }

    @Test func retryReplacesEmptyRawArtifactFromFailedRun() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let imported = try await repository.importMedia(at: fixture.sourceURL, title: "Porada")
        // Simulate the legacy silent failure: a persisted 0-segment artifact
        // (e.g. produced by a text-only engine before segment synthesis).
        let emptyArtifact = FluidVoiceMeoTranscriptArtifact(
            meetingID: imported.meeting.id,
            kind: .raw,
            provenance: FluidVoiceMeoTranscriptionProvenance(
                engine: "parakeet-tdt",
                engineVersion: nil,
                model: "parakeet-tdt",
                language: "",
                sourceSHA256: imported.meeting.source.sha256
            ),
            segments: []
        )
        try await repository.save(
            FluidVoiceMeoDocument(meeting: imported.meeting, transcripts: [emptyArtifact])
        )

        let engine = StubMeetingTranscriptionEngine(result: Self.sampleTranscript())
        let model = FluidVoiceMeoViewModel(repository: repository, engine: engine, model: "m")
        await model.load()
        model.selectedMeetingID = imported.meeting.id
        await model.transcribeSelectedMeeting()

        let document = try #require(model.selectedDocument)
        let rawArtifacts = document.transcripts.filter { $0.kind == .raw }
        #expect(rawArtifacts.count == 1)
        #expect(rawArtifacts[0].segments.count == Self.sampleTranscript().segments.count)
        #expect(rawArtifacts[0].segments[0].text == "Ahoj.")
        #expect(model.errorMessage == nil)
    }

    @Test func renameMeetingPersistsAcrossReload() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let imported = try await repository.importMedia(at: fixture.sourceURL, title: "Pôvodný názov")
        let model = FluidVoiceMeoViewModel(repository: repository, engine: StubMeetingTranscriptionEngine(result: Self.sampleTranscript()), model: "m")
        await model.load()
        model.selectedMeetingID = imported.meeting.id

        await model.renameMeeting(to: "Porada o systéme")

        #expect(model.selectedDocument?.meeting.title == "Porada o systéme")
        let reloaded = try await repository.loadDocument(id: imported.meeting.id)
        #expect(reloaded.meeting.title == "Porada o systéme")
        #expect(reloaded.meeting.id == imported.meeting.id)
        #expect(reloaded.meeting.source.sha256 == imported.meeting.source.sha256)
    }

    @Test func deleteSelectedMeetingRemovesRecordAndClearsSelection() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        try await repository.prepare()
        let otherSource = fixture.storeURL.appending(path: "other-source.m4a")
        try Data("other".utf8).write(to: otherSource)
        let first = try await repository.importMedia(at: fixture.sourceURL, title: "Prvá")
        let other = try await repository.importMedia(at: otherSource, title: "Iná")
        let model = FluidVoiceMeoViewModel(repository: repository, engine: StubMeetingTranscriptionEngine(result: Self.sampleTranscript()), model: "m")
        await model.load()
        model.selectedMeetingID = first.meeting.id

        await model.deleteSelectedMeeting()

        #expect(model.selectedMeetingID == nil)
        #expect(model.documents.map { $0.meeting.id } == [other.meeting.id])
        let meetingDir = await repository.meetingDirectoryURL(for: first.meeting.id)
        #expect(FileManager.default.fileExists(atPath: meetingDir.path) == false)
        // The original import source is untouched.
        #expect(FileManager.default.fileExists(atPath: fixture.sourceURL.path) == true)
    }

    @Test func deleteWithoutSelectionIsSafe() async throws {
        let fixture = try Self.makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.rootURL) }

        let repository = FluidVoiceMeoFileMeetingRepository(rootURL: fixture.storeURL)
        let imported = try await repository.importMedia(at: fixture.sourceURL, title: "Porada")
        let model = FluidVoiceMeoViewModel(repository: repository, engine: StubMeetingTranscriptionEngine(result: Self.sampleTranscript()), model: "m")
        await model.load()
        model.selectedMeetingID = nil

        await model.deleteSelectedMeeting()

        #expect(try await repository.listDocuments().count == 1)
        #expect(model.errorMessage == nil)
    }

}
