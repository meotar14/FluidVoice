#if SWIFT_PACKAGE
@testable import FluidVoiceMeoCore
#else
@testable import FluidVoice_Debug
#endif
import Foundation
import Testing

struct FluidVoiceMeoDocumentTests {
    private let sourceHash = String(repeating: "a", count: 64)

    @Test func codableRoundTripPreservesDocument() throws {
        let document = try self.makeDocument()

        let data = try JSONEncoder().encode(document)
        let decoded = try JSONDecoder().decode(FluidVoiceMeoDocument.self, from: data)

        #expect(decoded == document)
    }

    @Test func rejectsArtifactForAnotherMeeting() throws {
        let meeting = self.makeMeeting()
        let artifact = self.makeArtifact(meetingID: UUID())

        #expect(throws: FluidVoiceMeoDocumentValidationError.artifactMeetingMismatch) {
            try FluidVoiceMeoDocument(meeting: meeting, transcripts: [artifact])
        }
    }

    @Test func rejectsProvenanceForAnotherSource() throws {
        let meeting = self.makeMeeting()
        let artifact = self.makeArtifact(meetingID: meeting.id, sourceHash: String(repeating: "b", count: 64))

        #expect(throws: FluidVoiceMeoDocumentValidationError.provenanceSourceMismatch) {
            try FluidVoiceMeoDocument(meeting: meeting, transcripts: [artifact])
        }
    }

    @Test func rejectsInvalidSegmentRangeDuringDecode() throws {
        let document = try self.makeDocument()
        let encoded = try JSONEncoder().encode(document)
        let json = try #require(String(data: encoded, encoding: .utf8))
        let invalidJSON = json.replacingOccurrences(
            of: "\"startMilliseconds\":0",
            with: "\"startMilliseconds\":2000"
        )

        #expect(throws: FluidVoiceMeoDocumentValidationError.invalidSegmentTimeRange) {
            _ = try JSONDecoder().decode(FluidVoiceMeoDocument.self, from: Data(invalidJSON.utf8))
        }
    }

    @Test func rejectsCleanedSegmentWithUnknownRawSource() throws {
        let meeting = self.makeMeeting()
        let cleaned = FluidVoiceMeoTranscriptArtifact(
            meetingID: meeting.id,
            kind: .cleaned,
            provenance: self.makeProvenance(),
            segments: [
                FluidVoiceMeoTranscriptSegment(
                    index: 0,
                    startMilliseconds: 0,
                    endMilliseconds: 1000,
                    text: "Dobrý deň.",
                    sourceSegmentIDs: [UUID()]
                ),
            ]
        )

        #expect(throws: FluidVoiceMeoDocumentValidationError.invalidSourceSegmentReference) {
            try FluidVoiceMeoDocument(meeting: meeting, transcripts: [cleaned])
        }
    }

    @Test func rejectsCleanedSegmentWithoutRawSource() throws {
        let meeting = self.makeMeeting()
        let cleaned = FluidVoiceMeoTranscriptArtifact(
            meetingID: meeting.id,
            kind: .cleaned,
            provenance: self.makeProvenance(),
            segments: [
                FluidVoiceMeoTranscriptSegment(
                    index: 0,
                    startMilliseconds: 0,
                    endMilliseconds: 1000,
                    text: "Dobrý deň."
                ),
            ]
        )

        #expect(throws: FluidVoiceMeoDocumentValidationError.invalidSourceSegmentReference) {
            try FluidVoiceMeoDocument(meeting: meeting, transcripts: [cleaned])
        }
    }


    // MARK: - Step 9 speaker persistence

    @Test func speakerNamesRoundTripThroughEncoder() throws {
        var document = try self.makeDocument()
        document = try document.withSpeakerNames(["Speaker 1": "Laco", "Speaker 2": "Martin"])
        let data = try JSONEncoder().encode(document)
        let decoded = try JSONDecoder().decode(FluidVoiceMeoDocument.self, from: data)
        #expect(decoded.speakerNames == ["Speaker 1": "Laco", "Speaker 2": "Martin"])
        #expect(decoded.displayName(forSpeakerLabel: "Speaker 1") == "Laco")
        #expect(decoded.displayName(forSpeakerLabel: "Unmapped") == "Unmapped")
    }

    @Test func legacyDocumentWithoutSpeakerNamesKeyDecodes() throws {
        var document = try self.makeDocument()
        document = try document.withSpeakerNames(["Speaker 1": "Laco"])
        let json = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(document))
        var object = try #require(json as? [String: Any])
        object.removeValue(forKey: "speakerNames")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(FluidVoiceMeoDocument.self, from: legacyData)
        #expect(decoded.speakerNames.isEmpty)
    }

    @Test func legacySegmentWithoutSpeakerLabelDecodesAsUnassigned() throws {
        let document = try self.makeDocument()
        let json = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(document))
        var object = try #require(json as? [String: Any])
        var transcripts = try #require(object["transcripts"] as? [[String: Any]])
        var segments = try #require(transcripts[0]["segments"] as? [[String: Any]])
        segments[0].removeValue(forKey: "speakerLabel")
        transcripts[0]["segments"] = segments
        object["transcripts"] = transcripts
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(FluidVoiceMeoDocument.self, from: legacyData)
        #expect(decoded.transcripts[0].segments[0].speakerLabel == nil)
    }

    @Test func hasDiarizationReflectsSegmentLabels() throws {
        let plain = try self.makeDocument()
        #expect(plain.hasDiarization == false)
        let meeting = self.makeMeeting()
        let labeled = try FluidVoiceMeoDocument(
            meeting: meeting,
            transcripts: [
                FluidVoiceMeoTranscriptArtifact(
                    meetingID: meeting.id,
                    kind: .raw,
                    provenance: plain.transcripts[0].provenance,
                    segments: [
                        FluidVoiceMeoTranscriptSegment(
                            index: 0,
                            startMilliseconds: 0,
                            endMilliseconds: 1_000,
                            text: "Ahoj.",
                            speakerLabel: "Speaker 1"
                        ),
                    ]
                ),
            ]
        )
        #expect(labeled.hasDiarization == true)
    }

    @Test func withSpeakerNamesPreservesTranscriptsMinutesAndMeeting() throws {
        let document = try self.makeDocument()
        let originalArtifact = document.transcripts[0]
        let updated = try document.withSpeakerNames(["Speaker 1": "Laco"])
        #expect(updated.meeting == document.meeting)
        #expect(updated.transcripts == document.transcripts)
        #expect(updated.minutes == document.minutes)
        #expect(updated.schemaVersion == document.schemaVersion)
        #expect(updated.speakerNames == ["Speaker 1": "Laco"])
        #expect(updated.transcripts[0].id == originalArtifact.id)
    }

    private func makeDocument(startMilliseconds: Int64 = 0, endMilliseconds: Int64 = 1000) throws -> FluidVoiceMeoDocument {
        let meeting = self.makeMeeting()
        return try FluidVoiceMeoDocument(
            meeting: meeting,
            transcripts: [self.makeArtifact(
                meetingID: meeting.id,
                startMilliseconds: startMilliseconds,
                endMilliseconds: endMilliseconds
            )]
        )
    }

    private func makeMeeting() -> FluidVoiceMeoMeeting {
        FluidVoiceMeoMeeting(
            title: "Porada",
            source: FluidVoiceMeoMediaSource(
                kind: .importedFile,
                originalFileName: "porada.m4a",
                sha256: self.sourceHash,
                byteCount: 42
            )
        )
    }

    private func makeArtifact(
        meetingID: UUID,
        sourceHash: String? = nil,
        startMilliseconds: Int64 = 0,
        endMilliseconds: Int64 = 1000
    ) -> FluidVoiceMeoTranscriptArtifact {
        FluidVoiceMeoTranscriptArtifact(
            meetingID: meetingID,
            kind: .raw,
            provenance: self.makeProvenance(sourceHash: sourceHash),
            segments: [
                FluidVoiceMeoTranscriptSegment(
                    index: 0,
                    startMilliseconds: startMilliseconds,
                    endMilliseconds: endMilliseconds,
                    text: "Dobrý deň."
                ),
            ]
        )
    }

    private func makeProvenance(sourceHash: String? = nil) -> FluidVoiceMeoTranscriptionProvenance {
        FluidVoiceMeoTranscriptionProvenance(
            engine: "transcribe.cpp",
            engineVersion: "0.1.2",
            model: "whisper-large-v3-Q8_0.gguf",
            language: "sk",
            sourceSHA256: sourceHash ?? self.sourceHash
        )
    }
}
