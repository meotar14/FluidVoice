import Foundation

/// Input for meeting intelligence: the transcript segments (raw or clean)
/// the minutes must be derived from and constrained to.
public struct MeetingIntelligenceRequest: Sendable {
    public let meetingID: UUID
    public let segments: [FluidVoiceMeoTranscriptSegment]
    public let language: String
    public let model: String

    public init(
        meetingID: UUID,
        segments: [FluidVoiceMeoTranscriptSegment],
        language: String,
        model: String
    ) {
        self.meetingID = meetingID
        self.segments = segments
        self.language = language
        self.model = model
    }
}

public enum MeetingIntelligenceError: Error, Equatable, Sendable {
    /// The provider endpoint is not loopback — meeting content must never
    /// leave this machine.
    case nonLoopbackEndpoint
    case invalidResponse
    /// The model referenced a segment ID that does not exist in the input.
    case unknownSourceSegment
    /// The model output did not conform to the expected schema.
    case invalidSchema(String)
}

/// Local meeting intelligence boundary. Implementations derive a summary,
/// decisions, action items and open questions from transcript segments, and
/// must only ever reference segment IDs that were provided as input.
public protocol MeetingIntelligenceProvider: Sendable {
    func generateMinutes(_ request: MeetingIntelligenceRequest) async throws -> FluidVoiceMeoMeetingMinutes
}
