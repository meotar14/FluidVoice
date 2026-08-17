import Foundation

/// Maps an engine-level `MeetingTranscript` into the persisted raw
/// `FluidVoiceMeoTranscriptArtifact`, applying the invariants the domain
/// document enforces: sequential indices, non-negative monotonic time ranges,
/// and non-empty segment text.
public enum MeetingTranscriptArtifactFactory {
    public static func makeRawArtifact(
        meetingID: UUID,
        sourceSHA256: String,
        transcript: MeetingTranscript
    ) throws -> FluidVoiceMeoTranscriptArtifact {
        var segments: [FluidVoiceMeoTranscriptSegment] = []

        for segment in transcript.segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            guard segment.startMilliseconds >= 0,
                  segment.endMilliseconds >= segment.startMilliseconds
            else {
                throw FluidVoiceMeoDocumentValidationError.invalidSegmentTimeRange
            }
            segments.append(
                FluidVoiceMeoTranscriptSegment(
                    id: segment.id,
                    index: segments.count,
                    startMilliseconds: segment.startMilliseconds,
                    endMilliseconds: segment.endMilliseconds,
                    text: text
                )
            )
        }

        let provenance = FluidVoiceMeoTranscriptionProvenance(
            engine: transcript.backend.engine,
            engineVersion: transcript.backend.engineVersion,
            model: transcript.backend.model,
            language: transcript.language,
            sourceSHA256: sourceSHA256
        )

        return FluidVoiceMeoTranscriptArtifact(
            meetingID: meetingID,
            kind: .raw,
            provenance: provenance,
            segments: segments
        )
    }
}
