import Foundation

/// Deterministic, conservative assignment of diarization speaker turns to
/// transcript segments by timestamp overlap.
///
/// Rules (all deterministic):
/// - A segment is assigned the speaker whose turn covers the LARGEST fraction
///   of the segment's duration (overlap fraction = overlap / segment duration).
/// - Assignment happens only when that fraction is at least 0.5 (a strict
///   majority of the segment lies inside one speaker's turn).
/// - Ties are broken by the earlier turn start (then by label, for stability).
/// - A segment with no turn covering >= 50% of its duration stays UNASSIGNED
///   (speakerLabel = nil). Meo never fabricates a speaker when alignment is
///   insufficient.
/// - Inputs and outputs are copied: segment identities, timestamps, text,
///   provenance and source references are never mutated.
public enum TranscriptDiarizationAssigner {
    /// Minimum fraction of a segment's duration that must lie inside the
    /// winning speaker turn for an assignment to be made.
    public static let minimumOverlapFraction = 0.5

    /// Assign speaker labels to the given segments using the given turns.
    /// Segments whose time ranges do not overlap a turn sufficiently are left
    /// unassigned (their `speakerLabel` stays nil).
    public static func assignSpeakers(
        to segments: [FluidVoiceMeoTranscriptSegment],
        turns: [FluidVoiceMeoSpeakerTurn]
    ) -> [FluidVoiceMeoTranscriptSegment] {
        segments.map { segment in
            let label = self.speakerLabel(
                forSegmentStartMilliseconds: segment.startMilliseconds,
                endMilliseconds: segment.endMilliseconds,
                turns: turns
            )
            return segment.withSpeakerLabel(label)
        }
    }

    /// Compute the winning speaker label for one segment time range.
    public static func speakerLabel(
        forSegmentStartMilliseconds startMs: Int64,
        endMilliseconds endMs: Int64,
        turns: [FluidVoiceMeoSpeakerTurn]
    ) -> String? {
        let segmentDuration = Double(max(0, endMs - startMs))
        guard segmentDuration > 0 else { return nil }

        var best: (fraction: Double, turn: FluidVoiceMeoSpeakerTurn)?

        for turn in turns {
            let turnStartMs = turn.startSeconds * 1000
            let turnEndMs = turn.endSeconds * 1000
            guard turnEndMs > turnStartMs else { continue }

            let overlap = max(0, min(Double(endMs), turnEndMs) - max(Double(startMs), turnStartMs))
            guard overlap > 0 else { continue }

            let fraction = overlap / segmentDuration
            let isBetter: Bool
            if let current = best {
                // Deterministic ordering: higher fraction wins; ties go to the
                // earlier turn start, then the lexicographically smaller label.
                if fraction != current.fraction {
                    isBetter = fraction > current.fraction
                } else if turn.startSeconds != current.turn.startSeconds {
                    isBetter = turn.startSeconds < current.turn.startSeconds
                } else {
                    isBetter = turn.speakerLabel < current.turn.speakerLabel
                }
            } else {
                isBetter = true
            }

            if isBetter {
                best = (fraction, turn)
            }
        }

        guard let best else { return nil }
        guard best.fraction >= self.minimumOverlapFraction else { return nil }
        return best.turn.speakerLabel
    }
}
