import Foundation

/// A contiguous stretch of speech attributed to one speaker, in wall-clock
/// seconds relative to the start of the meeting media.
///
/// This is the neutral diarization result consumed by the Meo Core layer.
/// Implementations (e.g. the FluidAudio `OfflineDiarizerManager` adapter in
/// the Fluid integration layer) translate their own representation into this
/// one; the Core layer never sees FluidAudio types.
public struct FluidVoiceMeoSpeakerTurn: Sendable, Equatable {
    /// Stable per-run speaker identifier (e.g. "Speaker 1", "Speaker 2").
    /// Meo assigns labels in chronological order of first appearance.
    public let speakerLabel: String

    /// Start of the turn in seconds (0-based, relative to the media start).
    public let startSeconds: Double

    /// End of the turn in seconds (exclusive).
    public let endSeconds: Double

    public init(speakerLabel: String, startSeconds: Double, endSeconds: Double) {
        self.speakerLabel = speakerLabel
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

/// Abstraction over local speaker diarization, in the same spirit as
/// `MeetingTranscriptionEngine`.
///
/// Implementations MUST be entirely local: no meeting audio or derived data
/// may leave the Mac (model downloads are acceptable; media uploads are not).
public protocol MeetingDiarizationProvider: Sendable {
    /// Diarize the audio file at `fileURL` into chronological speaker turns.
    ///
    /// Returns an empty array when no speech is detected. Throws on genuine
    /// failures (model preparation, unsupported hardware, unreadable media).
    func diarize(fileURL: URL) async throws -> [FluidVoiceMeoSpeakerTurn]
}
