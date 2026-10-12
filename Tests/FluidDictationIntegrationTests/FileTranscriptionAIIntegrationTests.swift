@testable import FluidVoice_Debug
import Foundation
import Testing

@Suite(.serialized)
@MainActor
struct FileTranscriptionAIIntegrationTests {
    @Test func visibleProfilesReturnsExistingAdvancedPromptProfilesByName() {
        self.withPromptSettingsRestored {
            let settings = SettingsStore.shared
            self.resetPromptSettings(settings)
            let later = SettingsStore.DictationPromptProfile(name: "Meeting Minutes SK", prompt: "Minutes", mode: .dictate)
            let earlier = SettingsStore.DictationPromptProfile(name: "Action Items", prompt: "Actions", mode: .dictate)
            settings.dictationPromptProfiles = [later, earlier]

            let profiles = FileTranscriptionAIIntegration.visibleProfiles(settings: settings)

            #expect(profiles.map(\.name) == ["Action Items", "Meeting Minutes SK"])
        }
    }

    @Test func selectedProfilePromptIsRenderedAgainstTranscript() throws {
        self.withPromptSettingsRestored {
            let settings = SettingsStore.shared
            self.resetPromptSettings(settings)
            let profile = SettingsStore.DictationPromptProfile(
                name: "Meeting Minutes SK",
                prompt: "Produce Slovak minutes from this transcript:\n${transcript}",
                mode: .dictate
            )
            settings.dictationPromptProfiles = [profile]

            let invocation = FileTranscriptionAIIntegration.makeInvocation(
                entry: self.makeEntry(text: "Dohodli sme dalsi postup."),
                profile: profile,
                settings: settings
            )

            #expect(invocation.userMessage.contains("Produce Slovak minutes"))
            #expect(invocation.userMessage.contains("Dohodli sme dalsi postup."))
            #expect(invocation.userMessage.contains("${transcript}") == false)
        }
    }

    @Test func explicitDictatePromptOmitsBasePrompt() throws {
        self.withPromptSettingsRestored {
            let settings = SettingsStore.shared
            self.resetPromptSettings(settings)
            let profile = SettingsStore.DictationPromptProfile(
                name: "Clean Transcript SK",
                prompt: "Clean this transcript only.",
                mode: .dictate
            )

            let invocation = FileTranscriptionAIIntegration.makeInvocation(
                entry: self.makeEntry(text: "raw text"),
                profile: profile,
                settings: settings
            )

            #expect(invocation.promptText == profile.prompt)
            #expect(invocation.userMessage.contains(SettingsStore.basePromptText(for: .dictate)) == false)
        }
    }

    @Test func speakerSegmentsArePassedToPromptWithoutChangingOriginalTranscript() throws {
        let entry = self.makeEntry(
            text: "Original transcript remains here.",
            speakerSegments: [
                SpeakerTranscriptSegment(speaker: "Speaker 1", startSeconds: 0, endSeconds: 2.5, text: "Ahoj."),
                SpeakerTranscriptSegment(speaker: "Speaker 2", startSeconds: 2.5, endSeconds: 5, text: "Suhlasim."),
            ]
        )
        let profile = SettingsStore.DictationPromptProfile(
            name: "Executive Summary",
            prompt: "Summarize:\n${transcript}",
            mode: .dictate
        )

        let invocation = FileTranscriptionAIIntegration.makeInvocation(entry: entry, profile: profile)

        #expect(entry.text == "Original transcript remains here.")
        #expect(invocation.transcriptText.contains("[0.0-2.5] Speaker 1: Ahoj."))
        #expect(invocation.transcriptText.contains("[2.5-5.0] Speaker 2: Suhlasim."))
    }

    @Test func historyRoundTripsAIOutputsBackwardCompatibly() throws {
        let output = FileTranscriptionAIOutput(
            profileID: "p1",
            profileName: "Meeting Minutes SK",
            promptMode: .dictate,
            text: "Minutes output.",
            providerID: "ollama",
            model: "llama3"
        )
        let entry = self.makeEntry(text: "Original transcript.", aiOutputs: [output])
        let data = try JSONEncoder().encode(entry)
        let decoded = try JSONDecoder().decode(FileTranscriptionEntry.self, from: data)
        #expect(decoded.text == "Original transcript.")
        #expect(decoded.aiOutputs.first?.text == "Minutes output.")
        #expect(decoded.speakerSegments.isEmpty)

        let legacy = """
        {"id":"AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA","timestamp":0,"fileName":"a.wav",
         "duration":1,"processingTime":1,"confidence":0.9,"text":"hi","speakerSegments":[]}
        """
        let legacyEntry = try JSONDecoder().decode(FileTranscriptionEntry.self, from: Data(legacy.utf8))
        #expect(legacyEntry.aiOutputs.isEmpty)
        #expect(legacyEntry.text == "hi")
    }

    @Test func upstreamUpdaterAllowedOnlyForUpstreamIdentity() {
        #expect(FluidVoiceMeoProductPolicy.upstreamUpdateAllowed(bundleIdentifier: "com.FluidApp.app") == true)
        #expect(FluidVoiceMeoProductPolicy.upstreamUpdateAllowed(bundleIdentifier: "com.fluidvoicemeo.app") == false)
        #expect(FluidVoiceMeoProductPolicy.upstreamUpdateAllowed(bundleIdentifier: nil) == false)
    }

    @Test func profileSpecificProviderAndModelAreRespected() {
        self.withPromptSettingsRestored {
            let settings = SettingsStore.shared
            self.resetPromptSettings(settings)
            let profile = SettingsStore.DictationPromptProfile(
                id: "profile-provider",
                name: "Technical Meeting Summary",
                prompt: "Summarize.",
                mode: .dictate
            )
            settings.dictationPromptProfiles = [profile]
            settings.selectedProviderID = "openai"
            settings.selectedModelByProvider = ["openai": "gpt-4.1-mini"]
            settings.setDictationPromptConfiguration(
                SettingsStore.DictationPromptConfiguration(
                    providerID: "ollama",
                    modelName: "llama3.1:8b"
                ),
                for: .profile(profile.id)
            )

            let route = DictationProviderRoute.resolveForFileTranscriptionPrompt(
                settings: settings,
                profile: profile
            )

            #expect(route.providerID == "ollama")
            #expect(route.model == "llama3.1:8b")
        }
    }

    @Test func localRoutesUseLongProcessingTimeout() {
        let local = DictationProviderRoute(
            providerID: "ollama",
            providerKey: "ollama",
            baseURL: "http://localhost:11434/v1",
            model: "qwen3.8:27b-mlx",
            apiKey: ""
        )
        let remote = DictationProviderRoute(
            providerID: "openai",
            providerKey: "openai",
            baseURL: "https://api.openai.com/v1",
            model: "gpt-4.1",
            apiKey: "key"
        )

        #expect(FileTranscriptionAIIntegration.timeoutSeconds(for: local) == 3_600)
        #expect(FileTranscriptionAIIntegration.timeoutSeconds(for: remote) == 120)
    }

    private func makeEntry(
        text: String,
        speakerSegments: [SpeakerTranscriptSegment] = [],
        aiOutputs: [FileTranscriptionAIOutput] = []
    ) -> FileTranscriptionEntry {
        FileTranscriptionEntry(
            id: UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA") ?? UUID(),
            timestamp: Date(timeIntervalSinceReferenceDate: 100),
            fileName: "test.m4a",
            duration: 9,
            processingTime: 1,
            confidence: 0.9,
            text: text,
            speakerSegments: speakerSegments,
            aiOutputs: aiOutputs
        )
    }

    private func resetPromptSettings(_ settings: SettingsStore) {
        settings.dictationPromptProfiles = []
        settings.selectedDictationPromptID = nil
        settings.dictationPromptConfigurations = [:]
        settings.selectedProviderID = "openai"
        settings.selectedModelByProvider = [:]
    }

    private func withPromptSettingsRestored(_ body: () -> Void) {
        let settings = SettingsStore.shared
        let profiles = settings.dictationPromptProfiles
        let selected = settings.selectedDictationPromptID
        let configurations = settings.dictationPromptConfigurations
        let providerID = settings.selectedProviderID
        let selectedModels = settings.selectedModelByProvider
        defer {
            settings.dictationPromptProfiles = profiles
            settings.selectedDictationPromptID = selected
            settings.dictationPromptConfigurations = configurations
            settings.selectedProviderID = providerID
            settings.selectedModelByProvider = selectedModels
        }
        body()
    }
}
