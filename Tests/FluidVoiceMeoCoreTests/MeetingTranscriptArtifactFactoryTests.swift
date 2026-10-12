#if SWIFT_PACKAGE
@testable import FluidVoiceMeoCore
#else
@testable import FluidVoice_Debug
#endif
import Foundation
import Testing

struct MeetingTranscriptArtifactFactoryTests {
    private let sourceHash = String(repeating: "a", count: 64)

    @Test func preservesSegmentTimestampsAndSequentialIndices() throws {
        let transcript = MeetingTranscript(
            language: "sk",
            segments: [
                MeoMeetingTranscriptSegment(startMilliseconds: 0, endMilliseconds: 1_500, text: "Dobrý deň."),
                MeoMeetingTranscriptSegment(startMilliseconds: 1_500, endMilliseconds: 3_000, text: "Poďme na vec."),
            ],
            backend: MeetingTranscriptBackendMetadata(engine: "transcribe.cpp", engineVersion: "0.1.2", model: "whisper-large-v3-Q8_0.gguf")
        )

        let artifact = try MeetingTranscriptArtifactFactory.makeRawArtifact(
            meetingID: UUID(),
            sourceSHA256: self.sourceHash,
            transcript: transcript
        )

        #expect(artifact.kind == .raw)
        #expect(artifact.segments.count == 2)
        #expect(artifact.segments[0].index == 0)
        #expect(artifact.segments[0].startMilliseconds == 0)
        #expect(artifact.segments[0].endMilliseconds == 1_500)
        #expect(artifact.segments[0].text == "Dobrý deň.")
        #expect(artifact.segments[1].index == 1)
        #expect(artifact.segments[1].startMilliseconds == 1_500)
    }

    @Test func dropsEmptySegmentsAndReindexes() throws {
        let transcript = MeetingTranscript(
            language: "sk",
            segments: [
                MeoMeetingTranscriptSegment(startMilliseconds: 0, endMilliseconds: 1_000, text: "   \n"),
                MeoMeetingTranscriptSegment(startMilliseconds: 1_000, endMilliseconds: 2_000, text: "Platí."),
                MeoMeetingTranscriptSegment(startMilliseconds: 2_000, endMilliseconds: 3_000, text: ""),
            ],
            backend: MeetingTranscriptBackendMetadata(engine: "e", engineVersion: nil, model: "m")
        )

        let artifact = try MeetingTranscriptArtifactFactory.makeRawArtifact(
            meetingID: UUID(),
            sourceSHA256: self.sourceHash,
            transcript: transcript
        )

        #expect(artifact.segments.count == 1)
        #expect(artifact.segments[0].index == 0)
        #expect(artifact.segments[0].text == "Platí.")
    }

    @Test func rejectsSegmentWithInvertedTimeRange() {
        let transcript = MeetingTranscript(
            language: "sk",
            segments: [
                MeoMeetingTranscriptSegment(startMilliseconds: 5_000, endMilliseconds: 1_000, text: "Zle."),
            ],
            backend: MeetingTranscriptBackendMetadata(engine: "e", engineVersion: nil, model: "m")
        )

        #expect(throws: FluidVoiceMeoDocumentValidationError.invalidSegmentTimeRange) {
            try MeetingTranscriptArtifactFactory.makeRawArtifact(
                meetingID: UUID(),
                sourceSHA256: self.sourceHash,
                transcript: transcript
            )
        }
    }

    @Test func writesProvenanceFromBackendAndLanguage() throws {
        let transcript = MeetingTranscript(
            language: "sk",
            detectedLanguage: "sk",
            segments: [
                MeoMeetingTranscriptSegment(startMilliseconds: 0, endMilliseconds: 1_000, text: "Text."),
            ],
            backend: MeetingTranscriptBackendMetadata(
                engine: "transcribe.cpp",
                engineVersion: "0.1.2",
                model: "whisper-large-v3-Q8_0.gguf"
            )
        )

        let artifact = try MeetingTranscriptArtifactFactory.makeRawArtifact(
            meetingID: UUID(),
            sourceSHA256: self.sourceHash,
            transcript: transcript
        )

        #expect(artifact.provenance.engine == "transcribe.cpp")
        #expect(artifact.provenance.engineVersion == "0.1.2")
        #expect(artifact.provenance.model == "whisper-large-v3-Q8_0.gguf")
        #expect(artifact.provenance.language == "sk")
        #expect(artifact.provenance.sourceSHA256 == self.sourceHash)
    }

    @Test func usesDetectedLanguageWhenLanguagePinIsEmpty() throws {
        let transcript = MeetingTranscript(
            language: "",
            detectedLanguage: "sk",
            segments: [
                MeoMeetingTranscriptSegment(startMilliseconds: 0, endMilliseconds: 1_000, text: "Text."),
            ],
            backend: MeetingTranscriptBackendMetadata(engine: "e", engineVersion: nil, model: "m")
        )

        let artifact = try MeetingTranscriptArtifactFactory.makeRawArtifact(
            meetingID: UUID(),
            sourceSHA256: self.sourceHash,
            transcript: transcript
        )

        #expect(artifact.provenance.language == "sk")
    }

    @Test func producedArtifactEmbedsIntoValidDocument() throws {
        let meeting = FluidVoiceMeoMeeting(
            title: "Porada",
            source: FluidVoiceMeoMediaSource(
                kind: .importedFile,
                originalFileName: "porada.m4a",
                sha256: self.sourceHash,
                byteCount: 42
            )
        )
        let transcript = MeetingTranscript(
            language: "sk",
            segments: [
                MeoMeetingTranscriptSegment(startMilliseconds: 0, endMilliseconds: 1_000, text: "Ahoj."),
            ],
            backend: MeetingTranscriptBackendMetadata(engine: "transcribe.cpp", engineVersion: nil, model: "whisper-large-v3-Q8_0.gguf")
        )

        let artifact = try MeetingTranscriptArtifactFactory.makeRawArtifact(
            meetingID: meeting.id,
            sourceSHA256: self.sourceHash,
            transcript: transcript
        )
        let document = try FluidVoiceMeoDocument(meeting: meeting, transcripts: [artifact])

        #expect(document.transcripts.count == 1)
        #expect(document.transcripts[0].kind == .raw)
    }
}
