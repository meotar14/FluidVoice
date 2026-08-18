import Foundation

extension FluidVoiceMeoTerminologyDictionary {
    /// Seeds a `global` terminology layer from the upstream FluidVoice Custom
    /// Dictionary (triggers → replacement), so existing user corrections carry
    /// over into Meo clean transcripts. Entries that would not change anything
    /// (empty replacement, empty aliases, alias identical to the replacement)
    /// are skipped.
    static func seededFromCustomDictionary(
        entries: [SettingsStore.CustomDictionaryEntry] = SettingsStore.shared.customDictionaryEntries
    ) -> FluidVoiceMeoTerminologyDictionary {
        let terms = entries.compactMap { entry -> FluidVoiceMeoTerminologyTerm? in
            let replacement = entry.replacement.trimmingCharacters(in: .whitespacesAndNewlines)
            let aliases = entry.triggers.filter {
                !$0.isEmpty && $0.lowercased() != replacement.lowercased()
            }
            guard !replacement.isEmpty, !aliases.isEmpty else { return nil }
            return FluidVoiceMeoTerminologyTerm(
                ruleID: "fluidvoice-custom-dictionary",
                canonical: replacement,
                aliases: aliases,
                scope: .global
            )
        }
        return FluidVoiceMeoTerminologyDictionary(terms: terms)
    }
}
