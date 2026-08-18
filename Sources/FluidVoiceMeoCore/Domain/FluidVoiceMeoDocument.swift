import Foundation

public struct FluidVoiceMeoSchemaVersion: Codable, Hashable, Sendable {
    public static let current = Self(major: 1, minor: 0)

    public let major: Int
    public let minor: Int

    public init(major: Int, minor: Int) {
        self.major = major
        self.minor = minor
    }
}

public struct FluidVoiceMeoMeeting: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var title: String
    public let createdAt: Date
    public let source: FluidVoiceMeoMediaSource

    public init(id: UUID = UUID(), title: String, createdAt: Date = Date(), source: FluidVoiceMeoMediaSource) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.source = source
    }

    /// Returns a copy with the given title (id/createdAt/source preserved).
    public func withTitle(_ title: String) -> FluidVoiceMeoMeeting {
        FluidVoiceMeoMeeting(id: self.id, title: title, createdAt: self.createdAt, source: self.source)
    }
}

public struct FluidVoiceMeoMediaSource: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case importedFile
        case recording
    }

    public let kind: Kind
    public let originalFileName: String
    public let sha256: String
    public let byteCount: Int64

    public init(kind: Kind, originalFileName: String, sha256: String, byteCount: Int64) {
        self.kind = kind
        self.originalFileName = originalFileName
        self.sha256 = sha256
        self.byteCount = byteCount
    }
}

/// One audited replacement applied while producing a cleaned transcript.
/// Records the exact raw span that was replaced and the rule that produced
/// the replacement, so every clean change is traceable back to its source.
public struct FluidVoiceMeoTranscriptCorrection: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let ruleID: String
    public let originalText: String
    public let replacementText: String
    public let confidence: Double?

    public init(
        id: UUID = UUID(),
        ruleID: String,
        originalText: String,
        replacementText: String,
        confidence: Double? = nil
    ) {
        self.id = id
        self.ruleID = ruleID
        self.originalText = originalText
        self.replacementText = replacementText
        self.confidence = confidence
    }
}

public struct FluidVoiceMeoTranscriptSegment: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let index: Int
    public let startMilliseconds: Int64
    public let endMilliseconds: Int64
    public let text: String
    public let speakerLabel: String?
    public let sourceSegmentIDs: [UUID]
    /// Audited patches applied to produce this (cleaned) segment. Raw segments
    /// always carry an empty array.
    public let corrections: [FluidVoiceMeoTranscriptCorrection]

    public init(
        id: UUID = UUID(),
        index: Int,
        startMilliseconds: Int64,
        endMilliseconds: Int64,
        text: String,
        speakerLabel: String? = nil,
        sourceSegmentIDs: [UUID] = [],
        corrections: [FluidVoiceMeoTranscriptCorrection] = []
    ) {
        self.id = id
        self.index = index
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
        self.text = text
        self.speakerLabel = speakerLabel
        self.sourceSegmentIDs = sourceSegmentIDs
        self.corrections = corrections
    }

    private enum CodingKeys: String, CodingKey {
        case id, index, startMilliseconds, endMilliseconds, text, speakerLabel, sourceSegmentIDs, corrections
    }

    /// Backward-compatible decoding: documents written before the
    /// `corrections` field existed decode with an empty correction list.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.index = try container.decode(Int.self, forKey: .index)
        self.startMilliseconds = try container.decode(Int64.self, forKey: .startMilliseconds)
        self.endMilliseconds = try container.decode(Int64.self, forKey: .endMilliseconds)
        self.text = try container.decode(String.self, forKey: .text)
        self.speakerLabel = try container.decodeIfPresent(String.self, forKey: .speakerLabel)
        self.sourceSegmentIDs = try container.decodeIfPresent([UUID].self, forKey: .sourceSegmentIDs) ?? []
        self.corrections = try container.decodeIfPresent([FluidVoiceMeoTranscriptCorrection].self, forKey: .corrections) ?? []
    }

    /// Returns a copy of this segment with a new speaker label. All other
    /// fields (id, index, timestamps, text, source references, corrections)
    /// are preserved exactly.
    public func withSpeakerLabel(_ label: String?) -> FluidVoiceMeoTranscriptSegment {
        FluidVoiceMeoTranscriptSegment(
            id: self.id,
            index: self.index,
            startMilliseconds: self.startMilliseconds,
            endMilliseconds: self.endMilliseconds,
            text: self.text,
            speakerLabel: label,
            sourceSegmentIDs: self.sourceSegmentIDs,
            corrections: self.corrections
        )
    }
}

public struct FluidVoiceMeoTranscriptionProvenance: Codable, Hashable, Sendable {
    public let engine: String
    public let engineVersion: String?
    public let model: String
    public let language: String
    public let sourceSHA256: String

    public init(engine: String, engineVersion: String?, model: String, language: String, sourceSHA256: String) {
        self.engine = engine
        self.engineVersion = engineVersion
        self.model = model
        self.language = language
        self.sourceSHA256 = sourceSHA256
    }
}

public struct FluidVoiceMeoTranscriptArtifact: Codable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case raw
        case cleaned
    }

    public let id: UUID
    public let meetingID: UUID
    public let kind: Kind
    public let createdAt: Date
    public let provenance: FluidVoiceMeoTranscriptionProvenance
    public let segments: [FluidVoiceMeoTranscriptSegment]

    public init(
        id: UUID = UUID(),
        meetingID: UUID,
        kind: Kind,
        createdAt: Date = Date(),
        provenance: FluidVoiceMeoTranscriptionProvenance,
        segments: [FluidVoiceMeoTranscriptSegment]
    ) {
        self.id = id
        self.meetingID = meetingID
        self.kind = kind
        self.createdAt = createdAt
        self.provenance = provenance
        self.segments = segments
    }
}

/// A decision taken during the meeting, traceable to transcript segments.
public struct FluidVoiceMeoIntelligenceDecision: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let summary: String
    public let sourceSegmentIDs: [UUID]

    public init(
        id: UUID = UUID(),
        summary: String,
        sourceSegmentIDs: [UUID]
    ) {
        self.id = id
        self.summary = summary
        self.sourceSegmentIDs = sourceSegmentIDs
    }
}

/// An action item with optional owner/deadline (null when not stated) and
/// transcript segment references.
public struct FluidVoiceMeoIntelligenceActionItem: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let summary: String
    public let owner: String?
    public let deadline: String?
    public let sourceSegmentIDs: [UUID]

    public init(
        id: UUID = UUID(),
        summary: String,
        owner: String? = nil,
        deadline: String? = nil,
        sourceSegmentIDs: [UUID]
    ) {
        self.id = id
        self.summary = summary
        self.owner = owner
        self.deadline = deadline
        self.sourceSegmentIDs = sourceSegmentIDs
    }
}

/// Local meeting intelligence output: summary, decisions, action items and
/// open questions. Every decision/action reference existing transcript
/// segment IDs; owner and deadline are nullable by design (never invented).
public struct FluidVoiceMeoMeetingMinutes: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let meetingID: UUID
    public let createdAt: Date
    public let summary: String
    public let decisions: [FluidVoiceMeoIntelligenceDecision]
    public let actionItems: [FluidVoiceMeoIntelligenceActionItem]
    public let openQuestions: [String]
    public let model: String

    public init(
        id: UUID = UUID(),
        meetingID: UUID,
        createdAt: Date = Date(),
        summary: String,
        decisions: [FluidVoiceMeoIntelligenceDecision] = [],
        actionItems: [FluidVoiceMeoIntelligenceActionItem] = [],
        openQuestions: [String] = [],
        model: String
    ) {
        self.id = id
        self.meetingID = meetingID
        self.createdAt = createdAt
        self.summary = summary
        self.decisions = decisions
        self.actionItems = actionItems
        self.openQuestions = openQuestions
        self.model = model
    }
}

public enum FluidVoiceMeoDocumentValidationError: Error, Equatable, Sendable {
    case unsupportedSchemaVersion(Int)
    case invalidSourceHash
    case negativeSourceByteCount
    case artifactMeetingMismatch
    case provenanceSourceMismatch
    case duplicateSegmentID
    case invalidSourceSegmentReference
    case invalidSegmentIndex
    case invalidSegmentTimeRange
    case emptySegmentText
}

public struct FluidVoiceMeoDocument: Codable, Hashable, Sendable {
    public let schemaVersion: FluidVoiceMeoSchemaVersion
    public let meeting: FluidVoiceMeoMeeting
    public let transcripts: [FluidVoiceMeoTranscriptArtifact]
    public let minutes: [FluidVoiceMeoMeetingMinutes]
    /// Per-meeting speaker display names: diarization label (e.g. "Speaker 1")
    /// mapped to a user-provided display name (e.g. "Laco"). Labels without an
    /// entry render as themselves. Optional; documents without diarization
    /// carry an empty mapping.
    public let speakerNames: [String: String]

    public init(
        schemaVersion: FluidVoiceMeoSchemaVersion = .current,
        meeting: FluidVoiceMeoMeeting,
        transcripts: [FluidVoiceMeoTranscriptArtifact] = [],
        minutes: [FluidVoiceMeoMeetingMinutes] = [],
        speakerNames: [String: String] = [:]
    ) throws {
        self.schemaVersion = schemaVersion
        self.meeting = meeting
        self.transcripts = transcripts
        self.minutes = minutes
        self.speakerNames = speakerNames
        try self.validate()
    }

    /// Returns a copy of this document with the given speaker display names.
    /// Everything else (schema version, meeting, transcripts, minutes) is
    /// preserved exactly. Throws if the resulting document fails validation.
    public func withSpeakerNames(_ names: [String: String]) throws -> FluidVoiceMeoDocument {
        try FluidVoiceMeoDocument(
            schemaVersion: self.schemaVersion,
            meeting: self.meeting,
            transcripts: self.transcripts,
            minutes: self.minutes,
            speakerNames: names
        )
    }

    /// The display name to render for a diarization speaker label.
    public func displayName(forSpeakerLabel label: String) -> String {
        self.speakerNames[label] ?? label
    }

    /// True when any transcript segment carries a diarization speaker label.
    public var hasDiarization: Bool {
        self.transcripts.contains { artifact in
            artifact.segments.contains { $0.speakerLabel != nil }
        }
    }

    public func validate() throws {
        guard self.schemaVersion.major == FluidVoiceMeoSchemaVersion.current.major else {
            throw FluidVoiceMeoDocumentValidationError.unsupportedSchemaVersion(self.schemaVersion.major)
        }
        guard Self.isSHA256(self.meeting.source.sha256) else {
            throw FluidVoiceMeoDocumentValidationError.invalidSourceHash
        }
        guard self.meeting.source.byteCount >= 0 else {
            throw FluidVoiceMeoDocumentValidationError.negativeSourceByteCount
        }

        let rawSegmentIDs = Set(
            self.transcripts
                .filter { $0.kind == .raw }
                .flatMap { $0.segments.map(\.id) }
        )
        let allTranscriptSegmentIDs = Set(
            self.transcripts.flatMap { $0.segments.map(\.id) }
        )
        for artifact in self.transcripts {
            guard artifact.meetingID == self.meeting.id else {
                throw FluidVoiceMeoDocumentValidationError.artifactMeetingMismatch
            }
            guard artifact.provenance.sourceSHA256 == self.meeting.source.sha256 else {
                throw FluidVoiceMeoDocumentValidationError.provenanceSourceMismatch
            }
            var artifactSegmentIDs = Set<UUID>()
            for (expectedIndex, segment) in artifact.segments.enumerated() {
                guard artifactSegmentIDs.insert(segment.id).inserted else {
                    throw FluidVoiceMeoDocumentValidationError.duplicateSegmentID
                }
                guard segment.index == expectedIndex else {
                    throw FluidVoiceMeoDocumentValidationError.invalidSegmentIndex
                }
                guard segment.startMilliseconds >= 0, segment.endMilliseconds >= segment.startMilliseconds else {
                    throw FluidVoiceMeoDocumentValidationError.invalidSegmentTimeRange
                }
                guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw FluidVoiceMeoDocumentValidationError.emptySegmentText
                }
                guard artifact.kind == .cleaned || segment.sourceSegmentIDs.isEmpty else {
                    throw FluidVoiceMeoDocumentValidationError.invalidSourceSegmentReference
                }
                guard artifact.kind == .raw || !segment.sourceSegmentIDs.isEmpty else {
                    throw FluidVoiceMeoDocumentValidationError.invalidSourceSegmentReference
                }
                guard segment.sourceSegmentIDs.allSatisfy(rawSegmentIDs.contains) else {
                    throw FluidVoiceMeoDocumentValidationError.invalidSourceSegmentReference
                }
            }
        }

        for minutes in self.minutes {
            guard minutes.meetingID == self.meeting.id else {
                throw FluidVoiceMeoDocumentValidationError.artifactMeetingMismatch
            }
            let references = minutes.decisions.flatMap(\.sourceSegmentIDs)
                + minutes.actionItems.flatMap(\.sourceSegmentIDs)
            guard references.allSatisfy(allTranscriptSegmentIDs.contains) else {
                throw FluidVoiceMeoDocumentValidationError.invalidSourceSegmentReference
            }
        }
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy(\.isHexDigit)
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, meeting, transcripts, minutes, speakerNames
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(FluidVoiceMeoSchemaVersion.self, forKey: .schemaVersion)
        self.meeting = try container.decode(FluidVoiceMeoMeeting.self, forKey: .meeting)
        self.transcripts = try container.decode([FluidVoiceMeoTranscriptArtifact].self, forKey: .transcripts)
        self.minutes = try container.decodeIfPresent([FluidVoiceMeoMeetingMinutes].self, forKey: .minutes) ?? []
        self.speakerNames = try container.decodeIfPresent([String: String].self, forKey: .speakerNames) ?? [:]
        try self.validate()
    }
}
