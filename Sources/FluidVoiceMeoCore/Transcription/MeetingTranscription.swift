import Foundation

/// Transcription errors surfaced by the Meo pipeline.
public enum FluidVoiceMeoTranscriptionError: Error, Equatable, Sendable, LocalizedError {
    /// The backend produced no speech/segments for the whole recording.
    case emptyTranscript

    public var errorDescription: String? {
        switch self {
        case .emptyTranscript:
            return "No speech was detected in this recording; nothing was transcribed."
        }
    }
}

/// Immutable transcription job configuration. Model and language are fixed at
/// the start of a run so every chunk of the same meeting is decoded with the
/// same backend and language pin — never switched mid-job.
public struct MeetingTranscriptionRequest: Hashable, Sendable {
    public let sourceURL: URL
    public let model: String
    public let language: String
    public let chunkDurationSeconds: Double
    public let terminologyHints: [String]

    public init(
        sourceURL: URL,
        model: String,
        language: String,
        chunkDurationSeconds: Double = 20 * 60,
        terminologyHints: [String] = []
    ) {
        self.sourceURL = sourceURL
        self.model = model
        self.language = language
        self.chunkDurationSeconds = chunkDurationSeconds
        self.terminologyHints = terminologyHints
    }
}

/// Capabilities an engine advertises before a run, so the coordinator can
/// reject a request the backend cannot satisfy (e.g. missing timestamps).
public struct MeetingTranscriptionCapabilities: Hashable, Sendable {
    public let supportsSegmentTimestamps: Bool
    public let supportsLanguageHint: Bool
    public let maxAudioMilliseconds: Int64?

    public init(
        supportsSegmentTimestamps: Bool,
        supportsLanguageHint: Bool,
        maxAudioMilliseconds: Int64? = nil
    ) {
        self.supportsSegmentTimestamps = supportsSegmentTimestamps
        self.supportsLanguageHint = supportsLanguageHint
        self.maxAudioMilliseconds = maxAudioMilliseconds
    }
}

/// One transcribed span with a stable identity and timing. IDs are generated
/// by the engine adapter and remain stable across re-runs of the pipeline so
/// cleaned segments can reference them later.
public struct MeoMeetingTranscriptSegment: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let startMilliseconds: Int64
    public let endMilliseconds: Int64
    public let text: String

    public init(id: UUID = UUID(), startMilliseconds: Int64, endMilliseconds: Int64, text: String) {
        self.id = id
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
        self.text = text
    }
}

/// Backend identity recorded for reproducibility. Kept separate from the
/// domain provenance so the factory can decide how to persist it.
public struct MeetingTranscriptBackendMetadata: Hashable, Sendable {
    public let engine: String
    public let engineVersion: String?
    public let model: String

    public init(engine: String, engineVersion: String?, model: String) {
        self.engine = engine
        self.engineVersion = engineVersion
        self.model = model
    }
}

/// Engine output: the effective language plus timestamped segments and the
/// backend that produced them.
public struct MeetingTranscript: Hashable, Sendable {
    public let language: String
    public let detectedLanguage: String?
    public let segments: [MeoMeetingTranscriptSegment]
    public let backend: MeetingTranscriptBackendMetadata

    public init(
        language: String,
        detectedLanguage: String? = nil,
        segments: [MeoMeetingTranscriptSegment],
        backend: MeetingTranscriptBackendMetadata
    ) {
        self.language = language
        self.detectedLanguage = detectedLanguage
        self.segments = segments
        self.backend = backend
    }
}

/// FluidVoice Meo-facing transcription boundary. Implementations adapt an
/// upstream STT provider (e.g. Whisper) and return timestamped segments with
/// stable IDs, never just a flat string.
public protocol MeetingTranscriptionEngine {
    var capabilities: MeetingTranscriptionCapabilities { get }
    func transcribe(_ request: MeetingTranscriptionRequest) async throws -> MeetingTranscript
}
