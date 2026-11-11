import Foundation

struct FileTranscriptionAIOutput: Codable, Identifiable, Equatable {
    let id: UUID
    let createdAt: Date
    let profileID: String
    let profileName: String
    let promptMode: SettingsStore.PromptMode
    let text: String
    let providerID: String
    let model: String

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        profileID: String,
        profileName: String,
        promptMode: SettingsStore.PromptMode,
        text: String,
        providerID: String,
        model: String
    ) {
        self.id = id
        self.createdAt = createdAt
        self.profileID = profileID
        self.profileName = profileName
        self.promptMode = promptMode
        self.text = text
        self.providerID = providerID
        self.model = model
    }
}

enum FileTranscriptionAIIntegration {
    struct Invocation: Equatable {
        let promptText: String
        let transcriptText: String
        let userMessage: String
    }

    struct Result: Equatable {
        let output: FileTranscriptionAIOutput
        let promptText: String
        let userMessage: String
    }

    static func visibleProfiles(settings: SettingsStore = .shared) -> [SettingsStore.DictationPromptProfile] {
        settings.dictationPromptProfiles
            .filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func process(
        entry: FileTranscriptionEntry,
        profile: SettingsStore.DictationPromptProfile,
        settings: SettingsStore = .shared
    ) async throws -> Result {
        let transcript = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else {
            throw AIProcessingError.emptyResponse
        }

        let route = DictationProviderRoute.resolveForFileTranscriptionPrompt(
            settings: settings,
            profile: profile
        )
        guard !route.providerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIProcessingError.noVerifiedProvider
        }
        guard !route.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIProcessingError.missingModel(provider: route.providerKey)
        }

        let invocation = self.makeInvocation(
            entry: entry,
            profile: profile,
            settings: settings
        )

        let outputText: String
        if route.usesPrivateAI || PrivateAIIntegrationService.shouldHandleDictation(model: route.model) {
            let response = try await PrivateAIIntegrationService.shared.enhanceDictation(
                invocation.userMessage,
                runtime: PrivateAIIntegrationService.RuntimeConfiguration(
                    selectedProviderID: route.providerID,
                    providerKey: route.providerKey,
                    baseURL: route.baseURL,
                    model: route.model,
                    apiKey: route.apiKey,
                    localModelPath: PrivateAIIntegrationService.configuredLocalModelPath,
                    usesStablePromptPrefixKVCache: settings.privateAIPrefixKVCacheEnabled,
                usesFluid1Boost: settings.privateAIBoostEnabled,
                contextTokenLimit: settings.privateAIContextTokenLimit
                ),
                context: PrivateAIIntegrationService.AppContext(
                    appName: "File Transcription",
                    bundleID: Bundle.main.bundleIdentifier ?? "",
                    windowTitle: entry.fileName,
                    appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
                )
            )
            outputText = response.outputText
        } else {
            let isLocal = ModelRepository.shared.isLocalEndpoint(route.baseURL)
            if !isLocal, route.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw AIProcessingError.missingAPIKey(provider: route.providerKey)
            }
            let response = try await LLMClient.shared.call(
                self.config(
                    userMessage: invocation.userMessage,
                    route: route,
                    settings: settings
                )
            )
            outputText = response.content
        }

        let trimmedOutput = outputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOutput.isEmpty else {
            throw AIProcessingError.emptyResponse
        }

        return Result(
            output: FileTranscriptionAIOutput(
                profileID: profile.id,
                profileName: profile.name,
                promptMode: profile.mode.normalized,
                text: trimmedOutput,
                providerID: route.providerID,
                model: route.model
            ),
            promptText: invocation.promptText,
            userMessage: invocation.userMessage
        )
    }

    static func makeInvocation(
        entry: FileTranscriptionEntry,
        profile: SettingsStore.DictationPromptProfile,
        settings: SettingsStore = .shared
    ) -> Invocation {
        let promptText = settings.systemPrompt(forFileTranscriptionProfile: profile)
        let transcriptForPrompt = self.transcriptText(from: entry)
        let userMessage = SettingsStore.renderDictationUserMessage(
            promptText: promptText,
            transcript: transcriptForPrompt
        )
        return Invocation(
            promptText: promptText,
            transcriptText: transcriptForPrompt,
            userMessage: userMessage
        )
    }

    static func transcriptText(from entry: FileTranscriptionEntry) -> String {
        guard !entry.speakerSegments.isEmpty else { return entry.text }
        return entry.speakerSegments.map { segment in
            let start = String(format: "%.1f", segment.startSeconds)
            let end = String(format: "%.1f", segment.endSeconds)
            return "[\(start)-\(end)] \(segment.speaker): \(segment.text)"
        }.joined(separator: "\n")
    }

    private static func config(
        userMessage: String,
        route: DictationProviderRoute,
        settings: SettingsStore
    ) -> LLMClient.Config {
        var extraParams: [String: Any] = [:]
        if let config = settings.getReasoningConfig(forModel: route.model, provider: route.providerKey), config.isEnabled {
            extraParams[config.parameterName] = config.parameterName == "enable_thinking"
                ? (config.parameterValue == "true")
                : config.parameterValue
        }

        var config = LLMClient.Config(
            messages: [["role": "user", "content": userMessage]],
            model: route.model,
            baseURL: route.baseURL,
            apiKey: route.apiKey,
            streaming: false,
            tools: [],
            temperature: settings.isTemperatureUnsupported(route.model, baseURL: route.baseURL) ? nil : 0.2,
            extraParameters: extraParams
        )
        config.timeoutSeconds = self.timeoutSeconds(for: route)
        if ModelRepository.shared.isLocalEndpoint(route.baseURL) {
            config.maxRetries = 1
        }
        return config
    }

    static func timeoutSeconds(for route: DictationProviderRoute) -> TimeInterval {
        ModelRepository.shared.isLocalEndpoint(route.baseURL) ? 3_600 : 120
    }
}

extension SettingsStore {
    func systemPrompt(forFileTranscriptionProfile profile: DictationPromptProfile) -> String {
        let mode = profile.mode.normalized
        // Upstream stores dictation prompts as explicit, complete prompts (the former
        // "send custom prompt only" toggle was migrated into the profile itself).
        if let explicit = self.shortcutOverrideSystemPrompt(for: profile, mode: mode) {
            return explicit
        }
        return Self.combineBasePrompt(for: mode, with: Self.customPromptBody(profile.prompt, mode: mode))
    }
}

extension DictationProviderRoute {
    static func resolveForFileTranscriptionPrompt(
        settings: SettingsStore,
        profile: SettingsStore.DictationPromptProfile
    ) -> Self {
        let selection: SettingsStore.DictationPromptSelection = .profile(profile.id)
        let configuration = settings.dictationPromptConfiguration(for: selection)
        let providerID = configuration.providerID.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = configuration.modelName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !providerID.isEmpty, !model.isEmpty else {
            return self.resolve(settings: settings)
        }

        return self.resolve(
            settings: settings,
            selectedProviderID: providerID,
            configuredModel: model,
            providerAPIKeys: settings.providerAPIKeys
        )
    }

    private static func resolve(
        settings: SettingsStore,
        selectedProviderID: String,
        configuredModel: String,
        providerAPIKeys: [String: String]
    ) -> Self {
        if selectedProviderID == PrivateAIProviderFeature.shared.providerID {
            return self.privateAIRoute(settings: settings)
        }

        let selectedModels = settings.selectedModelByProvider
        if let saved = settings.savedProviders.first(where: { $0.id == selectedProviderID }) {
            let key = "custom:\(saved.id)"
            return Self(
                providerID: selectedProviderID,
                providerKey: key,
                baseURL: saved.baseURL,
                model: configuredModel.isEmpty ? selectedModels[key] ?? saved.models.first ?? "" : configuredModel,
                apiKey: providerAPIKeys[key] ?? providerAPIKeys[selectedProviderID] ?? ""
            )
        }

        if ModelRepository.shared.isBuiltIn(selectedProviderID) {
            return Self(
                providerID: selectedProviderID,
                providerKey: selectedProviderID,
                baseURL: ModelRepository.shared.defaultBaseURL(for: selectedProviderID),
                model: configuredModel.isEmpty ? selectedModels[selectedProviderID] ?? ModelRepository.shared.defaultModels(for: selectedProviderID).first ?? "" : configuredModel,
                apiKey: providerAPIKeys[selectedProviderID] ?? ""
            )
        }

        return Self(
            providerID: selectedProviderID,
            providerKey: selectedProviderID,
            baseURL: "",
            model: configuredModel.isEmpty ? selectedModels[selectedProviderID] ?? "" : configuredModel,
            apiKey: providerAPIKeys[selectedProviderID] ?? ""
        )
    }
}
