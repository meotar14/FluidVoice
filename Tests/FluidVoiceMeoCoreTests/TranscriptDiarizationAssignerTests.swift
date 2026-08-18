#if SWIFT_PACKAGE
@testable import FluidVoiceMeoCore
#else
@testable import FluidVoice_Debug
#endif
import Foundation
import Testing

/// Deterministic timestamp-overlap speaker assignment (Step 9).
struct TranscriptDiarizationAssignerTests {
    private func segment(
        id: UUID = UUID(),
        index: Int = 0,
        startMilliseconds: Int64,
        endMilliseconds: Int64,
        text: String = "Ahoj."
    ) -> FluidVoiceMeoTranscriptSegment {
        FluidVoiceMeoTranscriptSegment(
            id: id,
            index: index,
            startMilliseconds: startMilliseconds,
            endMilliseconds: endMilliseconds,
            text: text
        )
    }

    private func turn(_ label: String, start: Double, end: Double) -> FluidVoiceMeoSpeakerTurn {
        FluidVoiceMeoSpeakerTurn(speakerLabel: label, startSeconds: start, endSeconds: end)
    }

    @Test func assignsSpeakerWhenSegmentFullyInsideTurn() {
        let segments = [self.segment(startMilliseconds: 2_000, endMilliseconds: 4_000)]
        let assigned = TranscriptDiarizationAssigner.assignSpeakers(
            to: segments,
            turns: [self.turn("Speaker 1", start: 0, end: 10)]
        )
        #expect(assigned[0].speakerLabel == "Speaker 1")
    }

    @Test func assignsTwoSpeakersByMajorityOverlap() {
        let segments = [
            self.segment(index: 0, startMilliseconds: 0, endMilliseconds: 4_000),
            self.segment(index: 1, startMilliseconds: 4_000, endMilliseconds: 9_000),
        ]
        let assigned = TranscriptDiarizationAssigner.assignSpeakers(
            to: segments,
            turns: [
                self.turn("Speaker 1", start: 0, end: 5),
                self.turn("Speaker 2", start: 5, end: 9),
            ]
        )
        #expect(assigned[0].speakerLabel == "Speaker 1")
        #expect(assigned[1].speakerLabel == "Speaker 2")
    }

    @Test func boundarySegmentAtExactHalfGoesToEarlierTurn() {
        // Segment [0,10] overlaps turn1 [0,5] (50%) and turn2 [5,15] (50%).
        // Deterministic rule: tie -> earlier turn start wins.
        let segments = [self.segment(startMilliseconds: 0, endMilliseconds: 10_000)]
        let assigned = TranscriptDiarizationAssigner.assignSpeakers(
            to: segments,
            turns: [
                self.turn("Speaker 2", start: 5, end: 15),
                self.turn("Speaker 1", start: 0, end: 5),
            ]
        )
        #expect(assigned[0].speakerLabel == "Speaker 1")
    }

    @Test func overlappingTurnsResolveToLargestOverlap() {
        // Turn1 [0,6] covers 60% of segment [0,10]; turn2 [4,14] covers 60%
        // as well — equal fractions -> earlier turn start (turn1) wins.
        let segments = [self.segment(startMilliseconds: 0, endMilliseconds: 10_000)]
        let assigned = TranscriptDiarizationAssigner.assignSpeakers(
            to: segments,
            turns: [
                self.turn("Speaker 2", start: 4, end: 14),
                self.turn("Speaker 1", start: 0, end: 6),
            ]
        )
        #expect(assigned[0].speakerLabel == "Speaker 1")
    }

    @Test func segmentInSpeechGapStaysUnassigned() {
        // Segment [5,7] sits entirely between turn1 [0,5] and turn2 [7,12].
        let segments = [self.segment(startMilliseconds: 5_000, endMilliseconds: 7_000)]
        let assigned = TranscriptDiarizationAssigner.assignSpeakers(
            to: segments,
            turns: [
                self.turn("Speaker 1", start: 0, end: 5),
                self.turn("Speaker 2", start: 7, end: 12),
            ]
        )
        #expect(assigned[0].speakerLabel == nil)
    }

    @Test func segmentWithInsufficientOverlapStaysUnassigned() {
        // Turn [0,2] covers only 40% of segment [0,5] — below the 50% rule.
        let segments = [self.segment(startMilliseconds: 0, endMilliseconds: 5_000)]
        let assigned = TranscriptDiarizationAssigner.assignSpeakers(
            to: segments,
            turns: [self.turn("Speaker 1", start: 0, end: 2)]
        )
        #expect(assigned[0].speakerLabel == nil)
    }

    @Test func emptyTurnsLeaveAllSegmentsUnassigned() {
        let segments = [self.segment(startMilliseconds: 0, endMilliseconds: 1_000)]
        let assigned = TranscriptDiarizationAssigner.assignSpeakers(to: segments, turns: [])
        #expect(assigned[0].speakerLabel == nil)
    }

    @Test func zeroDurationSegmentStaysUnassigned() {
        let segments = [self.segment(startMilliseconds: 500, endMilliseconds: 500)]
        let assigned = TranscriptDiarizationAssigner.assignSpeakers(
            to: segments,
            turns: [self.turn("Speaker 1", start: 0, end: 10)]
        )
        #expect(assigned[0].speakerLabel == nil)
    }

    @Test func assignmentPreservesAllOtherSegmentFields() {
        let sourceID = UUID()
        let segment = FluidVoiceMeoTranscriptSegment(
            id: sourceID,
            index: 7,
            startMilliseconds: 1_000,
            endMilliseconds: 2_500,
            text: "Nedotknutý text.",
            sourceSegmentIDs: [UUID()],
            corrections: [
                FluidVoiceMeoTranscriptCorrection(
                    ruleID: "r1",
                    originalText: "x",
                    replacementText: "y",
                    confidence: 0.5
                ),
            ]
        )
        let assigned = TranscriptDiarizationAssigner.assignSpeakers(
            to: [segment],
            turns: [self.turn("Speaker 1", start: 0, end: 10)]
        )[0]

        #expect(assigned.id == segment.id)
        #expect(assigned.index == segment.index)
        #expect(assigned.startMilliseconds == segment.startMilliseconds)
        #expect(assigned.endMilliseconds == segment.endMilliseconds)
        #expect(assigned.text == segment.text)
        #expect(assigned.sourceSegmentIDs == segment.sourceSegmentIDs)
        #expect(assigned.corrections == segment.corrections)
        #expect(assigned.speakerLabel == "Speaker 1")
    }

    @Test func unassignedSegmentsKeepTheirNilLabel() {
        let segments = [self.segment(startMilliseconds: 0, endMilliseconds: 1_000)]
        let assigned = TranscriptDiarizationAssigner.assignSpeakers(to: segments, turns: [])
        #expect(assigned[0].speakerLabel == nil)
    }

    @Test func fractionThresholdUsesSegmentDurationNotTurnDuration() {
        // Segment [1,9] (8s) vs turn [0,10] (10s): 100% of the segment is
        // covered even though the turn is longer.
        let segments = [self.segment(startMilliseconds: 1_000, endMilliseconds: 9_000)]
        let assigned = TranscriptDiarizationAssigner.assignSpeakers(
            to: segments,
            turns: [self.turn("Speaker 1", start: 0, end: 10)]
        )
        #expect(assigned[0].speakerLabel == "Speaker 1")
    }
}
