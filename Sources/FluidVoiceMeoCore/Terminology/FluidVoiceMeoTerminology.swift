import Foundation

/// Layered terminology scopes, from most general to most specific.
/// When several terms could match the same span, the higher-priority scope
/// wins (participant names > meeting > customer/vendor > company > global).
public enum FluidVoiceMeoTerminologyScope: String, Codable, Hashable, Sendable, CaseIterable {
    case global
    case company
    case customerVendor
    case meeting
    case participantNames

    /// Higher value = higher priority.
    public var priority: Int {
        switch self {
        case .global: 1
        case .company: 2
        case .customerVendor: 3
        case .meeting: 4
        case .participantNames: 5
        }
    }
}

/// A canonical term with aliases. Corrections are only applied on a
/// sufficiently precise whole-word match; ambiguity stays in the raw text.
/// The stable `ruleID` is recorded in every correction patch for auditability.
public struct FluidVoiceMeoTerminologyTerm: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public let ruleID: String
    public let canonical: String
    public let aliases: [String]
    public let scope: FluidVoiceMeoTerminologyScope
    public let confidence: Double?

    public init(
        id: UUID = UUID(),
        ruleID: String,
        canonical: String,
        aliases: [String],
        scope: FluidVoiceMeoTerminologyScope = .global,
        confidence: Double? = nil
    ) {
        self.id = id
        self.ruleID = ruleID
        self.canonical = canonical
        self.aliases = aliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        self.scope = scope
        self.confidence = confidence
    }
}

/// Immutable layered terminology dictionary.
public struct FluidVoiceMeoTerminologyDictionary: Codable, Hashable, Sendable {
    public let terms: [FluidVoiceMeoTerminologyTerm]

    public init(terms: [FluidVoiceMeoTerminologyTerm] = []) {
        self.terms = terms
    }

    /// Highest-priority term whose alias equals the given (lowercased) word,
    /// or nil when the word is unknown.
    public func term(matchingAlias word: String) -> FluidVoiceMeoTerminologyTerm? {
        let lowered = word.lowercased()
        return self.terms
            .filter { $0.aliases.contains(lowered) }
            .max { $0.scope.priority < $1.scope.priority }
    }
}
