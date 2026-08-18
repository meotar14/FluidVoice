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
    /// The local Ollama server could not be reached (not running, refused,
    /// timed out, ...). Carries a transport diagnostic only — never content.
    case connectionFailed(ConnectionFailure)
    /// Ollama answered with a non-200 HTTP status. `ollamaMessage` is the
    /// `error` field from Ollama's own JSON body (model-name diagnostics),
    /// never transcript content.
    case httpError(statusCode: Int, ollamaMessage: String?)
    /// The response body was not valid JSON or lacked the expected envelope.
    case malformedResponse(String)
    /// The response was empty or the model produced no content.
    case emptyResponse
    /// The model referenced a segment ID that does not exist in the input.
    case unknownSourceSegment
    /// The model output did not conform to the expected schema.
    case invalidSchema(String)

    public enum ConnectionFailure: Equatable, Sendable {
        /// Nothing is listening on the loopback Ollama endpoint.
        case notRunning
        /// The request timed out (model still loading or overloaded).
        case timeout
        /// Any other transport-level failure.
        case other(String)
    }
}

extension MeetingIntelligenceError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .nonLoopbackEndpoint:
            return "Meeting Intelligence endpoint must be loopback (127.0.0.1 or localhost). Meeting content never leaves this Mac."
        case .connectionFailed(.notRunning):
            return "Local Ollama is not running or unreachable at 127.0.0.1:11434. Start Ollama and try again."
        case .connectionFailed(.timeout):
            return "Local Ollama did not respond in time. The model may still be loading — try again."
        case .connectionFailed(.other(let detail)):
            return "Cannot reach local Ollama: \(detail)"
        case let .httpError(statusCode, ollamaMessage):
            if let ollamaMessage {
                return "Local Ollama returned HTTP \(statusCode): \(ollamaMessage)"
            }
            return "Local Ollama returned HTTP \(statusCode)."
        case .malformedResponse(let detail):
            return "Ollama response could not be parsed: \(detail)"
        case .emptyResponse:
            return "Ollama returned an empty response."
        case .unknownSourceSegment:
            return "The model referenced a transcript segment that was not provided as input."
        case .invalidSchema(let detail):
            return "Model output did not match the expected minutes schema: \(detail)"
        }
    }
}

/// Local meeting intelligence boundary. Implementations derive a summary,
/// decisions, action items and open questions from transcript segments, and
/// must only ever reference segment IDs that were provided as input.
public protocol MeetingIntelligenceProvider: Sendable {
    func generateMinutes(_ request: MeetingIntelligenceRequest) async throws -> FluidVoiceMeoMeetingMinutes
}
