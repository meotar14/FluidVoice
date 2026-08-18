import Foundation

/// Adapter from the app's local diarization capability to the Meo Core
/// `MeetingDiarizationProvider` seam.
///
/// The underlying implementation is `SpeakerDiarizationService`, which wraps
/// FluidAudio's `OfflineDiarizerManager` (local CoreML models; model files are
/// downloaded/staged on first use, meeting audio never leaves the Mac).
/// FluidAudio types never cross into the Meo Core layer — the adapter converts
/// `SpeakerDiarizationService.SpeakerTurn` (seconds-based) into the neutral
/// `FluidVoiceMeoSpeakerTurn`.
struct MeetingDiarizationProviderAdapter: MeetingDiarizationProvider {
    /// Whether the host platform can run diarization at all (false on Intel
    /// Macs, where FluidAudio diarization is unavailable).
    static var isSupported: Bool {
        SpeakerDiarizationService.isSupported
    }

    private let service: SpeakerDiarizationService

    /// - Parameter expectedSpeakers: Optional speaker-count hint for the
    ///   underlying clustering (nil lets the diarizer estimate the count).
    init(expectedSpeakers: Int? = nil) {
        self.service = SpeakerDiarizationService(expectedSpeakers: expectedSpeakers)
    }

    func diarize(fileURL: URL) async throws -> [FluidVoiceMeoSpeakerTurn] {
        let turns = try await self.service.diarize(fileURL: fileURL)
        return turns.map {
            FluidVoiceMeoSpeakerTurn(
                speakerLabel: $0.speakerLabel,
                startSeconds: $0.startSeconds,
                endSeconds: $0.endSeconds
            )
        }
    }
}
