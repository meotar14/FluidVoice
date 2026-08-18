#if SWIFT_PACKAGE
@testable import FluidVoiceMeoCore
#else
@testable import FluidVoice_Debug
#endif
import Foundation
import Testing

struct TranscriptCleanupServiceTests {
    private let sourceHash = String(repeating: "a", count: 64)

    private func makeRawArtifact(
        segments: [FluidVoiceMeoTranscriptSegment],
        meetingID: UUID = UUID()
    ) -> FluidVoiceMeoTranscriptArtifact {
        FluidVoiceMeoTranscriptArtifact(
            meetingID: meetingID,
            kind: .raw,
            provenance: FluidVoiceMeoTranscriptionProvenance(
                engine: "Whisper (Universal)",
                engineVersion: nil,
                model: "whisper-large-v3-Q8_0.gguf",
                language: "sk",
                sourceSHA256: self.sourceHash
            ),
            segments: segments
        )
    }

    @Test func appliesVendorTerminologyWithAuditablePatches() throws {
        let rawSegmentID = try #require(UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"))
        let raw = self.makeRawArtifact(segments: [
            FluidVoiceMeoTranscriptSegment(
                id: rawSegmentID,
                index: 0,
                startMilliseconds: 0,
                endMilliseconds: 1_500,
                text: "Používame akcionarsky system od dodávateľa."
            ),
        ])
        let terminology = FluidVoiceMeoTerminologyDictionary(terms: [
            FluidVoiceMeoTerminologyTerm(
                ruleID: "vendor-v1",
                canonical: "akcionársky systém",
                aliases: ["akcionarsky system"],
                scope: .customerVendor,
                confidence: 0.9
            ),
        ])

        let artifact = try TranscriptCleanupService.makeCleanArtifact(from: raw, terminology: terminology)
        let cleaned = try #require(artifact)

        #expect(cleaned.kind == .cleaned)
        #expect(cleaned.provenance.engine == "meo-cleanup")
        #expect(cleaned.provenance.model == "conservative-rules-v1")
        #expect(cleaned.provenance.language == "sk")
        #expect(cleaned.provenance.sourceSHA256 == self.sourceHash)
        #expect(cleaned.segments.count == 1)
        #expect(cleaned.segments[0].text == "Používame akcionársky systém od dodávateľa.")
        #expect(cleaned.segments[0].sourceSegmentIDs == [rawSegmentID])
        let correction = try #require(cleaned.segments[0].corrections.first)
        #expect(correction.ruleID == "vendor-v1")
        #expect(correction.originalText == "akcionarsky system")
        #expect(correction.replacementText == "akcionársky systém")
        #expect(correction.confidence == 0.9)
    }

    @Test func leavesAmbiguousAndPartialMatchesRaw() throws {
        let raw = self.makeRawArtifact(segments: [
            FluidVoiceMeoTranscriptSegment(
                index: 0,
                startMilliseconds: 0,
                endMilliseconds: 1_000,
                text: "Používame akcionarsky system."
            ),
            FluidVoiceMeoTranscriptSegment(
                index: 1,
                startMilliseconds: 1_000,
                endMilliseconds: 2_000,
                text: "akcionarskyx system nie je zhoda."
            ),
        ])
        let terminology = FluidVoiceMeoTerminologyDictionary(terms: [
            FluidVoiceMeoTerminologyTerm(
                ruleID: "vendor-v1",
                canonical: "akcionársky systém",
                aliases: ["akcionarsky system"],
                scope: .customerVendor
            ),
        ])

        let artifact = try TranscriptCleanupService.makeCleanArtifact(from: raw, terminology: terminology)
        let cleaned = try #require(artifact)

        #expect(cleaned.segments[0].text == "Používame akcionársky systém.")
        #expect(cleaned.segments[0].corrections.count == 1)
        // Partial/ambiguous match stays untouched — no word boundary matched.
        #expect(cleaned.segments[1].text == "akcionarskyx system nie je zhoda.")
        #expect(cleaned.segments[1].corrections.isEmpty)
    }

    @Test func collapsesConsecutiveIdenticalSegmentsWithSourceReferences() throws {
        let first = try #require(UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
        let second = try #require(UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
        let third = try #require(UUID(uuidString: "33333333-3333-3333-3333-333333333333"))
        let fourth = try #require(UUID(uuidString: "44444444-4444-4444-4444-444444444444"))
        let raw = self.makeRawArtifact(segments: [
            FluidVoiceMeoTranscriptSegment(id: first, index: 0, startMilliseconds: 0, endMilliseconds: 1_000, text: "Áno."),
            FluidVoiceMeoTranscriptSegment(id: second, index: 1, startMilliseconds: 1_000, endMilliseconds: 2_000, text: "Áno."),
            FluidVoiceMeoTranscriptSegment(id: third, index: 2, startMilliseconds: 2_000, endMilliseconds: 3_000, text: "Áno."),
            FluidVoiceMeoTranscriptSegment(id: fourth, index: 3, startMilliseconds: 3_000, endMilliseconds: 4_000, text: "Pokračujeme."),
        ])

        let artifact = try TranscriptCleanupService.makeCleanArtifact(
            from: raw,
            terminology: FluidVoiceMeoTerminologyDictionary()
        )
        let cleaned = try #require(artifact)

        #expect(cleaned.segments.count == 2)
        #expect(cleaned.segments[0].text == "Áno.")
        #expect(cleaned.segments[0].startMilliseconds == 0)
        #expect(cleaned.segments[0].endMilliseconds == 3_000)
        #expect(cleaned.segments[0].sourceSegmentIDs == [first, second, third])
        #expect(cleaned.segments[1].text == "Pokračujeme.")
        #expect(cleaned.segments[1].sourceSegmentIDs == [fourth])
    }

    @Test func neverMutatesTheRawArtifact() throws {
        let raw = self.makeRawArtifact(segments: [
            FluidVoiceMeoTranscriptSegment(
                index: 0,
                startMilliseconds: 0,
                endMilliseconds: 1_000,
                text: "akcionarsky system"
            ),
        ])
        let terminology = FluidVoiceMeoTerminologyDictionary(terms: [
            FluidVoiceMeoTerminologyTerm(
                ruleID: "vendor-v1",
                canonical: "akcionársky systém",
                aliases: ["akcionarsky system"]
            ),
        ])
        let snapshot = raw

        _ = try TranscriptCleanupService.makeCleanArtifact(from: raw, terminology: terminology)

        #expect(raw == snapshot)
        #expect(raw.kind == .raw)
        #expect(raw.segments[0].text == "akcionarsky system")
        #expect(raw.segments[0].sourceSegmentIDs.isEmpty)
        #expect(raw.segments[0].corrections.isEmpty)
    }

    @Test func returnsNilWhenNothingWouldChange() throws {
        let raw = self.makeRawArtifact(segments: [
            FluidVoiceMeoTranscriptSegment(
                index: 0,
                startMilliseconds: 0,
                endMilliseconds: 1_000,
                text: "Čistý text bez opráv."
            ),
        ])

        let cleaned = try TranscriptCleanupService.makeCleanArtifact(
            from: raw,
            terminology: FluidVoiceMeoTerminologyDictionary()
        )

        #expect(cleaned == nil)
    }

    @Test func producedCleanArtifactIsIdempotent() throws {
        let raw = self.makeRawArtifact(segments: [
            FluidVoiceMeoTranscriptSegment(
                index: 0,
                startMilliseconds: 0,
                endMilliseconds: 1_000,
                text: "akcionarsky system"
            ),
        ])
        let terminology = FluidVoiceMeoTerminologyDictionary(terms: [
            FluidVoiceMeoTerminologyTerm(
                ruleID: "vendor-v1",
                canonical: "akcionársky systém",
                aliases: ["akcionarsky system"]
            ),
        ])

        let firstArtifact = try TranscriptCleanupService.makeCleanArtifact(from: raw, terminology: terminology)
        let first = try #require(firstArtifact)
        let secondArtifact = try TranscriptCleanupService.makeCleanArtifact(from: raw, terminology: terminology)
        let second = try #require(secondArtifact)

        #expect(first == second)
    }

    @Test func cleanedArtifactEmbedsIntoValidDocument() throws {
        let meeting = FluidVoiceMeoMeeting(
            title: "Porada",
            source: FluidVoiceMeoMediaSource(
                kind: .importedFile,
                originalFileName: "porada.wav",
                sha256: self.sourceHash,
                byteCount: 42
            )
        )
        let raw = self.makeRawArtifact(
            segments: [
                FluidVoiceMeoTranscriptSegment(
                    index: 0,
                    startMilliseconds: 0,
                    endMilliseconds: 1_000,
                    text: "akcionarsky system"
                ),
            ],
            meetingID: meeting.id
        )
        let terminology = FluidVoiceMeoTerminologyDictionary(terms: [
            FluidVoiceMeoTerminologyTerm(
                ruleID: "vendor-v1",
                canonical: "akcionársky systém",
                aliases: ["akcionarsky system"]
            ),
        ])
        let artifact = try TranscriptCleanupService.makeCleanArtifact(from: raw, terminology: terminology)
        let cleaned = try #require(artifact)

        let document = try FluidVoiceMeoDocument(meeting: meeting, transcripts: [raw, cleaned])

        #expect(document.transcripts.count == 2)
        // Validation would reject a cleaned segment without source references.
        #expect(throws: FluidVoiceMeoDocumentValidationError.invalidSourceSegmentReference) {
            let broken = FluidVoiceMeoTranscriptArtifact(
                meetingID: meeting.id,
                kind: .cleaned,
                provenance: cleaned.provenance,
                segments: [
                    FluidVoiceMeoTranscriptSegment(
                        index: 0,
                        startMilliseconds: 0,
                        endMilliseconds: 1_000,
                        text: "text"
                    ),
                ]
            )
            _ = try FluidVoiceMeoDocument(meeting: meeting, transcripts: [raw, broken])
        }
    }

    @Test func decodesLegacySegmentWithoutCorrectionsKey() throws {
        let json = """
        {
          "id" : "11111111-1111-1111-1111-111111111111",
          "index" : 0,
          "startMilliseconds" : 0,
          "endMilliseconds" : 1000,
          "text" : "Ahoj.",
          "speakerLabel" : null,
          "sourceSegmentIDs" : []
        }
        """
        let segment = try JSONDecoder().decode(FluidVoiceMeoTranscriptSegment.self, from: Data(json.utf8))

        #expect(segment.corrections.isEmpty)
        #expect(segment.text == "Ahoj.")
    }

    @Test func rejectsNonRawSourceArtifact() {
        let cleanedInput = FluidVoiceMeoTranscriptArtifact(
            meetingID: UUID(),
            kind: .cleaned,
            provenance: FluidVoiceMeoTranscriptionProvenance(
                engine: "meo-cleanup",
                engineVersion: nil,
                model: "conservative-rules-v1",
                language: "sk",
                sourceSHA256: self.sourceHash
            ),
            segments: []
        )

        #expect(throws: TranscriptCleanupServiceError.sourceIsNotRawArtifact) {
            _ = try TranscriptCleanupService.makeCleanArtifact(
                from: cleanedInput,
                terminology: FluidVoiceMeoTerminologyDictionary()
            )
        }
    }

    @Test func cleanArtifactPreservesSpeakerAttribution() throws {
        let raw = self.makeRawArtifact(segments: [
            FluidVoiceMeoTranscriptSegment(
                index: 0,
                startMilliseconds: 0,
                endMilliseconds: 1_000,
                text: "Používame akcionarsky system.",
                speakerLabel: "Speaker 1"
            ),
            FluidVoiceMeoTranscriptSegment(
                index: 1,
                startMilliseconds: 1_000,
                endMilliseconds: 2_000,
                text: "Pokračujme.",
                speakerLabel: "Speaker 2"
            ),
        ])
        let terminology = FluidVoiceMeoTerminologyDictionary(terms: [
            FluidVoiceMeoTerminologyTerm(
                ruleID: "vendor-v1",
                canonical: "akcionársky systém",
                aliases: ["akcionarsky system"],
                scope: .customerVendor,
                confidence: 0.9
            ),
        ])

        let artifact = try TranscriptCleanupService.makeCleanArtifact(from: raw, terminology: terminology)
        let cleaned = try #require(artifact)

        #expect(cleaned.segments.count == 2)
        #expect(cleaned.segments[0].speakerLabel == "Speaker 1")
        #expect(cleaned.segments[1].speakerLabel == "Speaker 2")
        // Source references and timestamps are unchanged by labeling.
        #expect(cleaned.segments[0].sourceSegmentIDs == [raw.segments[0].id])
        #expect(cleaned.segments[0].startMilliseconds == 0)
        #expect(cleaned.segments[0].endMilliseconds == 1_000)
    }

}
