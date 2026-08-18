import CryptoKit
import Foundation

public enum TranscriptCleanupServiceError: Error, Equatable, Sendable {
    case sourceIsNotRawArtifact
}

/// Deterministic conservative raw → clean processing.
///
/// Only two mechanical, meaning-preserving rules are applied:
///
/// 1. **Terminology correction** — whole-word, case-insensitive replacement of
///    aliases from a terminology dictionary. Every replacement is recorded as
///    an auditable `FluidVoiceMeoTranscriptCorrection` patch (rule ID +
///    confidence). Ambiguous spans are never guessed — they stay raw.
/// 2. **Repetition-loop collapse** — consecutive segments with identical text
///    (a common Whisper artifact) merge into one segment spanning the merged
///    range and referencing ALL source segment IDs.
///
/// The raw artifact is never mutated; the produced clean artifact references
/// the raw segment IDs it was derived from (document validation requires
/// non-empty source references for cleaned segments). When nothing changed,
/// no artifact is produced. Output is fully deterministic: cleaning the same
/// raw artifact twice yields byte-identical artifacts (stable IDs, stable
/// timestamps), so downstream references survive regeneration.
public enum TranscriptCleanupService {
    public static func makeCleanArtifact(
        from rawArtifact: FluidVoiceMeoTranscriptArtifact,
        terminology: FluidVoiceMeoTerminologyDictionary
    ) throws -> FluidVoiceMeoTranscriptArtifact? {
        guard rawArtifact.kind == .raw else {
            throw TranscriptCleanupServiceError.sourceIsNotRawArtifact
        }

        let merged = Self.collapseRepetitionLoops(rawArtifact.segments)

        var cleanedSegments: [FluidVoiceMeoTranscriptSegment] = []
        var appliedAnyCorrection = false
        for (index, workingSegment) in merged.enumerated() {
            let (text, corrections) = Self.applyTerminology(
                workingSegment.text,
                terminology: terminology,
                artifactID: rawArtifact.id,
                segmentIndex: index
            )
            if !corrections.isEmpty {
                appliedAnyCorrection = true
            }
            cleanedSegments.append(
                FluidVoiceMeoTranscriptSegment(
                    id: DeterministicUUID.make(name: "segment:\(rawArtifact.id.uuidString):\(index)"),
                    index: index,
                    startMilliseconds: workingSegment.startMilliseconds,
                    endMilliseconds: workingSegment.endMilliseconds,
                    text: text,
                    speakerLabel: workingSegment.speakerLabel,
                    sourceSegmentIDs: workingSegment.sourceSegmentIDs,
                    corrections: corrections
                )
            )
        }

        let anythingChanged = appliedAnyCorrection || merged.count != rawArtifact.segments.count
        guard anythingChanged else { return nil }

        return FluidVoiceMeoTranscriptArtifact(
            id: DeterministicUUID.make(name: "artifact:\(rawArtifact.id.uuidString)"),
            meetingID: rawArtifact.meetingID,
            kind: .cleaned,
            // Anchored to the source raw artifact so regenerating the clean
            // revision from the same raw artifact is fully deterministic.
            createdAt: rawArtifact.createdAt,
            provenance: FluidVoiceMeoTranscriptionProvenance(
                engine: "meo-cleanup",
                engineVersion: nil,
                model: "conservative-rules-v1",
                language: rawArtifact.provenance.language,
                sourceSHA256: rawArtifact.provenance.sourceSHA256
            ),
            segments: cleanedSegments
        )
    }

    // MARK: - Mechanical rules

    private struct WorkingSegment {
        let sourceSegmentIDs: [UUID]
        let startMilliseconds: Int64
        let endMilliseconds: Int64
        let text: String
        /// Speaker attribution carried from the raw source segment(s). Merged
        /// segments keep the label of their first source segment (deterministic).
        let speakerLabel: String?
    }

    /// Merges consecutive segments whose trimmed text is identical into one
    /// segment. The merged segment keeps the first start time, the last end
    /// time, and references every raw segment ID it was built from.
    private static func collapseRepetitionLoops(
        _ rawSegments: [FluidVoiceMeoTranscriptSegment]
    ) -> [WorkingSegment] {
        var result: [WorkingSegment] = []
        for segment in rawSegments {
            let normalizedText = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let lastIndex = result.indices.last,
               result[lastIndex].text == normalizedText
            {
                let previous = result[lastIndex]
                result[lastIndex] = WorkingSegment(
                    sourceSegmentIDs: previous.sourceSegmentIDs + [segment.id],
                    startMilliseconds: previous.startMilliseconds,
                    endMilliseconds: segment.endMilliseconds,
                    text: previous.text,
                    speakerLabel: previous.speakerLabel
                )
            } else {
                result.append(
                    WorkingSegment(
                        sourceSegmentIDs: [segment.id],
                        startMilliseconds: segment.startMilliseconds,
                        endMilliseconds: segment.endMilliseconds,
                        text: normalizedText,
                        speakerLabel: segment.speakerLabel
                    )
                )
            }
        }
        return result
    }

    /// Applies whole-word, case-insensitive terminology replacements.
    /// Longer aliases are tried first; each applied replacement is recorded
    /// as an auditable correction patch. Only exact alias matches at word
    /// boundaries are replaced — partial or ambiguous matches stay untouched.
    private static func applyTerminology(
        _ text: String,
        terminology: FluidVoiceMeoTerminologyDictionary,
        artifactID: UUID,
        segmentIndex: Int
    ) -> (text: String, corrections: [FluidVoiceMeoTranscriptCorrection]) {
        var current = text
        var corrections: [FluidVoiceMeoTranscriptCorrection] = []

        let terms = terminology.terms.sorted { lhs, rhs in
            (lhs.aliases.map(\.count).max() ?? 0) > (rhs.aliases.map(\.count).max() ?? 0)
        }

        for term in terms {
            for alias in term.aliases {
                let pattern = "(?<![\\p{L}\\p{N}])"
                    + NSRegularExpression.escapedPattern(for: alias)
                    + "(?![\\p{L}\\p{N}])"
                guard let regex = try? NSRegularExpression(
                    pattern: pattern,
                    options: [.caseInsensitive]
                ) else { continue }

                let nsString = current as NSString
                let matches = regex.matches(
                    in: current,
                    range: NSRange(location: 0, length: nsString.length)
                )
                guard !matches.isEmpty else { continue }

                var mutable = current
                // Apply right-to-left so earlier ranges stay valid.
                for match in matches.reversed() {
                    let original = nsString.substring(with: match.range)
                    guard let range = Range(match.range, in: mutable) else { continue }
                    mutable.replaceSubrange(range, with: term.canonical)
                    corrections.append(
                        FluidVoiceMeoTranscriptCorrection(
                            id: DeterministicUUID.make(
                                name: "correction:\(artifactID.uuidString):\(segmentIndex):\(term.ruleID):\(corrections.count)"
                            ),
                            ruleID: term.ruleID,
                            originalText: original,
                            replacementText: term.canonical,
                            confidence: term.confidence
                        )
                    )
                }
                current = mutable
            }
        }
        return (current, corrections)
    }
}

/// RFC 4122-style name-based (v5-like) deterministic UUIDs so that cleaning
/// the same raw artifact always yields the same clean artifact and segment
/// identities — downstream references stay valid across regeneration.
private enum DeterministicUUID {
    static func make(name: String) -> UUID {
        var hasher = SHA256()
        hasher.update(data: Data("fluidvoice-meo-cleanup".utf8))
        hasher.update(data: Data(name.utf8))
        let digest = hasher.finalize()
        var bytes = [UInt8](digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        let uuid = bytes.withUnsafeBytes { $0.load(as: uuid_t.self) }
        return UUID(uuid: uuid)
    }
}
