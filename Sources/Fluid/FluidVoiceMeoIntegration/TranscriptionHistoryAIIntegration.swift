import Foundation

enum TranscriptionHistoryAIIntegration {
    static func process(
        entry: TranscriptionHistoryEntry,
        profile: SettingsStore.DictationPromptProfile,
        settings: SettingsStore
    ) async throws -> TranscriptionHistoryAIOutput {
        let fileEntry = self.fileEntry(from: entry)
        let result = try await FileTranscriptionAIIntegration.process(
            entry: fileEntry,
            profile: profile,
            settings: settings
        )
        return TranscriptionHistoryAIOutput(fileOutput: result.output)
    }

    static func failureOutput(
        for profile: SettingsStore.DictationPromptProfile,
        error: Error,
        settings: SettingsStore
    ) -> TranscriptionHistoryAIOutput {
        let route = DictationProviderRoute.resolveForFileTranscriptionPrompt(
            settings: settings,
            profile: profile
        )
        return TranscriptionHistoryAIOutput(
            profileID: profile.id,
            profileName: profile.name,
            promptMode: profile.mode.normalized,
            text: "",
            providerID: route.providerID,
            model: route.model,
            errorMessage: error.localizedDescription
        )
    }

    static func fileEntry(from entry: TranscriptionHistoryEntry) -> FileTranscriptionEntry {
        FileTranscriptionEntry(
            id: entry.id,
            timestamp: entry.timestamp,
            fileName: entry.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? entry.appName
                : entry.windowTitle,
            duration: entry.audio.map { Double($0.durationMilliseconds) / 1000.0 } ?? 0,
            processingTime: 0,
            confidence: 1.0,
            text: entry.processedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? entry.rawText
                : entry.processedText
        )
    }
}
