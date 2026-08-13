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

public struct FluidVoiceMeoTranscriptSegment: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let index: Int
    public let startMilliseconds: Int64
    public let endMilliseconds: Int64
    public let text: String
    public let speakerLabel: String?
    public let sourceSegmentIDs: [UUID]

    public init(
        id: UUID = UUID(),
        index: Int,
        startMilliseconds: Int64,
        endMilliseconds: Int64,
        text: String,
        speakerLabel: String? = nil,
        sourceSegmentIDs: [UUID] = []
    ) {
        self.id = id
        self.index = index
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
        self.text = text
        self.speakerLabel = speakerLabel
        self.sourceSegmentIDs = sourceSegmentIDs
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

    public init(
        schemaVersion: FluidVoiceMeoSchemaVersion = .current,
        meeting: FluidVoiceMeoMeeting,
        transcripts: [FluidVoiceMeoTranscriptArtifact] = []
    ) throws {
        self.schemaVersion = schemaVersion
        self.meeting = meeting
        self.transcripts = transcripts
        try self.validate()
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
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.count == 64 && value.allSatisfy(\.isHexDigit)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try container.decode(FluidVoiceMeoSchemaVersion.self, forKey: .schemaVersion)
        self.meeting = try container.decode(FluidVoiceMeoMeeting.self, forKey: .meeting)
        self.transcripts = try container.decode([FluidVoiceMeoTranscriptArtifact].self, forKey: .transcripts)
        try self.validate()
    }
}
