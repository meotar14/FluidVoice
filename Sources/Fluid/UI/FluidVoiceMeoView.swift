import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class FluidVoiceMeoViewModel: ObservableObject {
    @Published private(set) var documents: [FluidVoiceMeoDocument] = []
    @Published var selectedMeetingID: UUID?
    @Published private(set) var isImporting = false
    @Published private(set) var isTranscribing = false
    @Published private(set) var isCleaning = false
    @Published private(set) var isGeneratingMinutes = false
    @Published private(set) var isDiarizing = false
    @Published var errorMessage: String?
    /// Locally installed Ollama models offered by the Meeting Intelligence
    /// picker (refreshed from `GET /api/tags`; degrades to the manual list).
    @Published private(set) var availableIntelligenceModels: [String] = []

    /// The Ollama model used for Meeting Intelligence minutes. Persisted
    /// independently of any upstream AI Enhancement/OpenAI configuration.
    @Published var meetingIntelligenceModel: String {
        didSet {
            guard self.meetingIntelligenceModel != oldValue else { return }
            UserDefaults.standard.set(
                self.meetingIntelligenceModel,
                forKey: Self.meetingIntelligenceModelDefaultsKey
            )
        }
    }

    private static let meetingIntelligenceModelDefaultsKey = "FluidVoiceMeo.MeetingIntelligenceModel"

    let repository: FluidVoiceMeoFileMeetingRepository

    private let injectedEngine: MeetingTranscriptionEngine?
    private let injectedDiarizationProvider: MeetingDiarizationProvider?
    private let intelligenceSession: URLSession
    private let model: String
    private let language: String

    init(
        repository: FluidVoiceMeoFileMeetingRepository = .applicationRepository(),
        engine: MeetingTranscriptionEngine? = nil,
        diarizationProvider: MeetingDiarizationProvider? = nil,
        intelligenceSession: URLSession = .shared,
        model: String? = nil,
        language: String = ""
    ) {
        self.repository = repository
        self.injectedEngine = engine
        self.injectedDiarizationProvider = diarizationProvider
        self.intelligenceSession = intelligenceSession
        self.model = model ?? Self.defaultModelName
        self.language = language
        let persistedModel = UserDefaults.standard.string(
            forKey: Self.meetingIntelligenceModelDefaultsKey
        )
        self.meetingIntelligenceModel = persistedModel ?? OllamaMeetingIntelligenceProvider.defaultModelName
    }

    /// The diarization provider. Defaults to the app's local
    /// FluidAudio-backed adapter; injected in tests.
    private lazy var diarizationProvider: MeetingDiarizationProvider = {
        self.injectedDiarizationProvider ?? MeetingDiarizationProviderAdapter()
    }()

    /// The transcription engine. The default adapts the app's selected upstream
    /// STT provider (Whisper, Parakeet, ...) via `FluidVoiceProviderAdapter`.
    /// Lazily created so tests that never transcribe do not touch app services.
    private lazy var engine: MeetingTranscriptionEngine = {
        self.injectedEngine ?? FluidVoiceProviderAdapter(
            provider: AppServices.shared.asr.fileTranscriptionProvider,
            engineVersion: nil
        )
    }()

    private static var defaultModelName: String {
        let selected = SettingsStore.shared.selectedSpeechModel
        return selected.whisperModelFile ?? selected.rawValue
    }

    var selectedDocument: FluidVoiceMeoDocument? {
        self.documents.first { $0.meeting.id == self.selectedMeetingID }
    }

    func load() async {
        do {
            self.documents = try await self.repository.listDocuments()
            if self.selectedMeetingID == nil {
                self.selectedMeetingID = self.documents.first?.meeting.id
            }
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    func importMedia(at url: URL) async {
        guard !self.isImporting else { return }
        self.isImporting = true
        self.errorMessage = nil
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScope {
                url.stopAccessingSecurityScopedResource()
            }
            self.isImporting = false
        }

        do {
            let title = url.deletingPathExtension().lastPathComponent
            let document = try await self.repository.importMedia(at: url, title: title)
            self.documents = try await self.repository.listDocuments()
            self.selectedMeetingID = document.meeting.id
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    /// Step 4d pipeline: resolve the stored source media, transcribe through
    /// the meeting engine, convert the result into an immutable raw artifact,
    /// append it to the document, and persist via the repository. On failure
    /// nothing is persisted and a previous valid artifact is never touched.
    /// An empty raw artifact (0 segments, e.g. from a previous failed run) is
    /// replaced on retry; a genuinely empty transcript is an error, never a
    /// silently persisted artifact.
    func transcribeSelectedMeeting() async {
        guard !self.isTranscribing, !self.isImporting else { return }
        guard let document = self.selectedDocument else { return }
        guard !document.transcripts.contains(where: { $0.kind == .raw && !$0.segments.isEmpty }) else {
            self.errorMessage = "This meeting already has a raw transcript."
            return
        }

        self.isTranscribing = true
        self.errorMessage = nil
        defer { self.isTranscribing = false }

        do {
            let mediaURL = try await self.repository.storedMediaURL(for: document)
            let request = MeetingTranscriptionRequest(
                sourceURL: mediaURL,
                model: self.model,
                language: self.language,
                // 60 s chunks keep per-chunk segments useful for text-only
                // providers (Parakeet/Apple Speech) that report no internal
                // segment timestamps. Whisper still returns its own fine
                // segments inside each chunk.
                chunkDurationSeconds: 60
            )
            let transcript = try await self.engine.transcribe(request)
            guard !transcript.segments.isEmpty else {
                throw FluidVoiceMeoTranscriptionError.emptyTranscript
            }
            let artifact = try MeetingTranscriptArtifactFactory.makeRawArtifact(
                meetingID: document.meeting.id,
                sourceSHA256: document.meeting.source.sha256,
                transcript: transcript
            )
            let withoutFailedArtifact = document.transcripts.filter {
                !($0.kind == .raw && $0.segments.isEmpty)
            }
            let updatedDocument = try FluidVoiceMeoDocument(
                schemaVersion: document.schemaVersion,
                meeting: document.meeting,
                transcripts: withoutFailedArtifact + [artifact]
            )
            try await self.repository.save(updatedDocument)
            self.documents = try await self.repository.listDocuments()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    /// Step 5: produce a conservative cleaned transcript from the raw one via
    /// `TranscriptCleanupService`, seeded with the upstream Custom Dictionary.
    /// The raw artifact is never mutated; cleaned segments reference raw IDs.
    func createCleanTranscript() async {
        guard !self.isCleaning, !self.isTranscribing, !self.isImporting else { return }
        guard let document = self.selectedDocument else { return }
        guard let rawArtifact = document.transcripts.first(where: { $0.kind == .raw }) else { return }
        guard !document.transcripts.contains(where: { $0.kind == .cleaned }) else {
            self.errorMessage = "This meeting already has a clean transcript."
            return
        }

        self.isCleaning = true
        self.errorMessage = nil
        defer { self.isCleaning = false }

        do {
            let terminology = FluidVoiceMeoTerminologyDictionary.seededFromCustomDictionary()
            guard let cleanedArtifact = try TranscriptCleanupService.makeCleanArtifact(
                from: rawArtifact,
                terminology: terminology
            ) else {
                self.errorMessage = "No conservative corrections were produced; the transcript is already clean."
                return
            }
            let updatedDocument = try FluidVoiceMeoDocument(
                schemaVersion: document.schemaVersion,
                meeting: document.meeting,
                transcripts: document.transcripts + [cleanedArtifact]
            )
            try await self.repository.save(updatedDocument)
            self.documents = try await self.repository.listDocuments()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    /// Step 9: run LOCAL speaker diarization on the stored meeting media and
    /// assign speaker labels to the raw transcript segments by timestamp
    /// overlap (see `TranscriptDiarizationAssigner`).
    ///
    /// On failure (including "no speech detected") nothing is persisted and
    /// the document stays untouched. Clean artifacts are NOT relabeled here:
    /// regenerating a clean transcript propagates the raw speaker attribution
    /// (TranscriptCleanupService carries `speakerLabel` from source segments).
    func diarizeSelectedMeeting() async {
        guard !self.isDiarizing, !self.isTranscribing, !self.isCleaning, !self.isImporting else { return }
        guard let document = self.selectedDocument else { return }
        guard document.transcripts.contains(where: { $0.kind == .raw }) else {
            self.errorMessage = "Transcribe the meeting before running diarization."
            return
        }

        self.isDiarizing = true
        self.errorMessage = nil
        defer { self.isDiarizing = false }

        do {
            let mediaURL = try await self.repository.storedMediaURL(for: document)
            let turns = try await self.diarizationProvider.diarize(fileURL: mediaURL)
            guard !turns.isEmpty else {
                self.errorMessage = "No speakers detected in this recording; nothing was changed."
                return
            }

            let updatedTranscripts = document.transcripts.map { artifact in
                guard artifact.kind == .raw else { return artifact }
                let assigned = TranscriptDiarizationAssigner.assignSpeakers(
                    to: artifact.segments,
                    turns: turns
                )
                guard assigned != artifact.segments else { return artifact }
                return FluidVoiceMeoTranscriptArtifact(
                    id: artifact.id,
                    meetingID: artifact.meetingID,
                    kind: artifact.kind,
                    createdAt: artifact.createdAt,
                    provenance: artifact.provenance,
                    segments: assigned
                )
            }
            let updatedDocument = try FluidVoiceMeoDocument(
                schemaVersion: document.schemaVersion,
                meeting: document.meeting,
                transcripts: updatedTranscripts,
                minutes: document.minutes,
                speakerNames: document.speakerNames
            )
            try await self.repository.save(updatedDocument)
            self.documents = try await self.repository.listDocuments()
        } catch {
            self.errorMessage = "Diarization failed: \(error.localizedDescription)"
        }
    }

    /// Persist a per-meeting display name for a diarization speaker label
    /// (e.g. "Speaker 1" -> "Laco"). An empty name removes the mapping.
    func renameSpeaker(_ label: String, to displayName: String) async {
        guard let document = self.selectedDocument else { return }
        var names = document.speakerNames
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            names.removeValue(forKey: label)
        } else {
            names[label] = trimmed
        }
        do {
            let updatedDocument = try document.withSpeakerNames(names)
            try await self.repository.save(updatedDocument)
            self.documents = try await self.repository.listDocuments()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    /// Rename the selected meeting title. Persists across restarts and is
    /// backward compatible with existing documents (only the title changes).
    func renameMeeting(to title: String) async {
        guard let document = self.selectedDocument else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let updatedDocument = try FluidVoiceMeoDocument(
                schemaVersion: document.schemaVersion,
                meeting: document.meeting.withTitle(trimmed),
                transcripts: document.transcripts,
                minutes: document.minutes,
                speakerNames: document.speakerNames
            )
            try await self.repository.save(updatedDocument)
            self.documents = try await self.repository.listDocuments()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    /// Delete the selected meeting: the Meo record AND its managed stored
    /// media, strictly inside the managed store. The user's original import
    /// source is never touched. Caller must confirm before invoking.
    func deleteSelectedMeeting() async {
        guard let meetingID = self.selectedMeetingID else { return }
        do {
            try await self.repository.deleteMeeting(id: meetingID)
            self.selectedMeetingID = nil
            self.documents = try await self.repository.listDocuments()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    /// Reveal the managed stored media file in Finder. Only the stored copy is
    /// revealed — never the original import source.
    func revealStoredMediaInFinder() async {
        guard let document = self.selectedDocument else { return }
        do {
            let mediaURL = try await self.repository.storedMediaURL(for: document)
            NSWorkspace.shared.activateFileViewerSelecting([mediaURL])
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }

    /// Refreshes the locally installed Ollama model list for the Meeting
    /// Intelligence picker. Never routes anything outside loopback.
    func refreshAvailableIntelligenceModels() async {
        self.availableIntelligenceModels = await OllamaMeetingIntelligenceProvider.availableModels(
            session: self.intelligenceSession
        )
    }

    /// Step 6: derive local meeting minutes (summary, decisions, action
    /// items) from the clean transcript (falling back to raw) via the local
    /// Ollama provider. Meeting content never leaves this machine.
    func generateMeetingMinutes() async {
        guard !self.isGeneratingMinutes, !self.isTranscribing, !self.isCleaning, !self.isImporting else { return }
        guard let document = self.selectedDocument else { return }
        guard document.minutes.allSatisfy({ $0.meetingID != document.meeting.id }) else {
            self.errorMessage = "This meeting already has minutes."
            return
        }
        let segments = document.transcripts.first { $0.kind == .cleaned }?.segments
            ?? document.transcripts.first { $0.kind == .raw }?.segments
        guard let segments, !segments.isEmpty else {
            self.errorMessage = "Transcribe the meeting before generating minutes."
            return
        }

        self.isGeneratingMinutes = true
        self.errorMessage = nil
        defer { self.isGeneratingMinutes = false }

        do {
            let provider = try OllamaMeetingIntelligenceProvider(
                baseURL: OllamaMeetingIntelligenceProvider.defaultLoopbackURL,
                model: self.meetingIntelligenceModel,
                session: self.intelligenceSession
            )
            let minutes = try await provider.generateMinutes(
                MeetingIntelligenceRequest(
                    meetingID: document.meeting.id,
                    segments: segments,
                    language: document.transcripts.first?.provenance.language ?? "unknown",
                    model: provider.model
                )
            )
            let updatedDocument = try FluidVoiceMeoDocument(
                schemaVersion: document.schemaVersion,
                meeting: document.meeting,
                transcripts: document.transcripts,
                minutes: document.minutes + [minutes]
            )
            try await self.repository.save(updatedDocument)
            self.documents = try await self.repository.listDocuments()
        } catch {
            self.errorMessage = error.localizedDescription
        }
    }
}

extension FluidVoiceMeoFileMeetingRepository {
    static func applicationRepository(fileManager: FileManager = .default) -> FluidVoiceMeoFileMeetingRepository {
        let baseURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return FluidVoiceMeoFileMeetingRepository(
            rootURL: baseURL.appending(path: "FluidVoiceMeo", directoryHint: .isDirectory),
            fileManager: fileManager
        )
    }
}

@MainActor
struct FluidVoiceMeoView: View {
    @StateObject private var model: FluidVoiceMeoViewModel
    @State private var isFileImporterPresented = false
    @State private var highlightedSegmentID: UUID?
    @State private var speakerRenameDrafts: [String: String] = [:]
    @State private var isRenamePresented = false
    @State private var renameDraft = ""
    @State private var isDeleteConfirmationPresented = false
    @Environment(\.theme) private var theme

    init() {
        _model = StateObject(wrappedValue: FluidVoiceMeoViewModel())
    }

    init(model: FluidVoiceMeoViewModel) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        VStack(spacing: 0) {
            self.header
            Divider()

            if self.model.documents.isEmpty {
                self.emptyState
            } else {
                HSplitView {
                    self.meetingList
                        .frame(minWidth: 240, idealWidth: 280, maxWidth: 340)
                    self.detail
                        .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(self.theme.palette.windowBackground)
        .task {
            await self.model.load()
        }
        .fileImporter(
            isPresented: self.$isFileImporterPresented,
            allowedContentTypes: [.audio, .movie],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case let .success(urls):
                guard let url = urls.first else { return }
                Task { await self.model.importMedia(at: url) }
            case let .failure(error):
                self.model.errorMessage = error.localizedDescription
            }
        }
        .alert(
            "Meetings",
            isPresented: Binding(
                get: { self.model.errorMessage != nil },
                set: {
                    if !$0 {
                        self.model.errorMessage = nil
                    }
                }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(self.model.errorMessage ?? "Unknown error")
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "person.2.wave.2.fill")
                .font(.system(size: 28))
                .foregroundStyle(Color.fluidGreen.gradient)

            VStack(alignment: .leading, spacing: 2) {
                Text("Meetings")
                    .font(.title2.weight(.semibold))
                Text("Local meeting archive")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                self.isFileImporterPresented = true
            } label: {
                Label(self.model.isImporting ? "Importing…" : "Import meeting", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .disabled(self.model.isImporting)
        }
        .padding(20)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No meetings", systemImage: "person.2.wave.2")
        } description: {
            Text("Import an audio or video file. The original stays on this Mac.")
        } actions: {
            Button("Import meeting") {
                self.isFileImporterPresented = true
            }
            .buttonStyle(.borderedProminent)
            .disabled(self.model.isImporting)
        }
    }

    private var meetingList: some View {
        List(self.model.documents, id: \.meeting.id, selection: self.$model.selectedMeetingID) { document in
            VStack(alignment: .leading, spacing: 5) {
                Text(document.meeting.title)
                    .font(.headline)
                    .lineLimit(2)
                Text(document.meeting.createdAt, format: .dateTime.day().month().year().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Label(self.status(for: document), systemImage: document.transcripts.isEmpty ? "tray.full" : "text.document")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
            .tag(document.meeting.id)
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private var detail: some View {
        if let document = model.selectedDocument {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        VStack(alignment: .leading, spacing: 8) {
                            let status = self.statusPresentation(document)
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Text(document.meeting.title)
                                    .font(.largeTitle.weight(.semibold))
                                Label(status.title, systemImage: status.systemImage)
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(status.tint)
                            }
                            HStack(spacing: 16) {
                                Text(document.meeting.createdAt, format: .dateTime.weekday().day().month().year().hour().minute())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Rename…") {
                                    self.renameDraft = document.meeting.title
                                    self.isRenamePresented = true
                                }
                                if !document.transcripts.isEmpty {
                                    Button("Reveal in Finder") {
                                        Task { await self.model.revealStoredMediaInFinder() }
                                    }
                                }
                                Button(role: .destructive) {
                                    self.isDeleteConfirmationPresented = true
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                .help("Delete this meeting and its stored media (the original file is never touched).")
                            }
                            .font(.callout)
                        }

                        self.metadataCard(document)
                        self.intelligenceCard()
                        if document.hasDiarization {
                            self.speakersSection(document)
                        }

                        let hasEmptyRawArtifact = document.transcripts.contains(where: { $0.kind == .raw && $0.segments.isEmpty })
                        if !document.transcripts.contains(where: { $0.kind == .raw && !$0.segments.isEmpty }) {
                            ContentUnavailableView {
                                Label(
                                    hasEmptyRawArtifact ? "Transcription failed" : "Ready for transcription",
                                    systemImage: "waveform"
                                )
                            } description: {
                                if hasEmptyRawArtifact {
                                    Text("The previous transcription attempt produced no segments. The stored media is intact — retry to transcribe it again.")
                                } else {
                                    Text("The original file is stored locally. Transcribe it to create the auditable raw transcript.")
                                }
                            } actions: {
                                if self.model.isTranscribing {
                                    HStack(spacing: 10) {
                                        ProgressView()
                                            .controlSize(.small)
                                        Text("Transcribing…")
                                    }
                                } else {
                                    Button {
                                        Task { await self.model.transcribeSelectedMeeting() }
                                    } label: {
                                        Label(
                                            hasEmptyRawArtifact ? "Retry transcription" : "Transcribe",
                                            systemImage: "waveform.badge.magnifyingglass"
                                        )
                                    }
                                    .buttonStyle(.borderedProminent)
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 220)
                        } else {
                            self.transcriptSection(
                                document,
                                highlightedSegmentID: self.highlightedSegmentID,
                                jumpToSource: { segmentID in
                                    withAnimation(.easeInOut(duration: 0.3)) {
                                        proxy.scrollTo(segmentID, anchor: .center)
                                    }
                                    self.highlightedSegmentID = segmentID
                                }
                            )
                            self.minutesSection(document) { segmentID in
                                withAnimation(.easeInOut(duration: 0.3)) {
                                    proxy.scrollTo(segmentID, anchor: .center)
                                }
                                self.highlightedSegmentID = segmentID
                            }
                        }
                    }
                    .padding(28)
                    .frame(maxWidth: 900, alignment: .leading)
                    .task { await self.model.refreshAvailableIntelligenceModels() }
                }
            }
            .alert("Rename meeting", isPresented: self.$isRenamePresented) {
                TextField("Title", text: self.$renameDraft)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let draft = self.renameDraft
                    Task { await self.model.renameMeeting(to: draft) }
                }
            }
            .confirmationDialog(
                "Delete this meeting?",
                isPresented: self.$isDeleteConfirmationPresented,
                titleVisibility: .visible
            ) {
                Button("Delete meeting and stored media", role: .destructive) {
                    Task { await self.model.deleteSelectedMeeting() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the meeting record and its managed copy of the audio from the FluidVoice Meo store. Your original source file is never touched.")
            }
        } else {
            ContentUnavailableView("Select a meeting", systemImage: "rectangle.and.hand.point.up.left")
        }
    }

    /// Compact status presentation for the meeting detail header. Derives the
    /// state from the document + in-flight flags; failures beyond the
    /// persisted empty-artifact case surface via the error alert with the
    /// action still available (retry).
    private func statusPresentation(
        _ document: FluidVoiceMeoDocument
    ) -> (title: String, systemImage: String, tint: Color) {
        if self.model.isDiarizing {
            return ("Diarizing…", "person.2.wave.2", .orange)
        }
        if self.model.isTranscribing {
            return ("Transcribing…", "waveform.badge.magnifyingglass", .orange)
        }
        if let raw = document.transcripts.first(where: { $0.kind == .raw }) {
            if raw.segments.isEmpty {
                return ("Transcription failed", "exclamationmark.triangle", .red)
            }
            let count = raw.segments.count
            return ("Transcribed · \(count) segment\(count == 1 ? "" : "s")", "checkmark.circle", Color.fluidGreen)
        }
        return ("Ready to transcribe", "waveform", Color.secondary)
    }

    /// Meeting Intelligence configuration card: explicitly identifies the
    /// provider as LOCAL Ollama, shows the loopback endpoint, and offers a
    /// picker of locally installed models (cloud models are filtered out —
    /// meeting content must never reach a cloud model, even via Ollama's
    /// own cloud proxy).
    private func intelligenceCard() -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Meeting Intelligence")
                    .font(.title2.weight(.semibold))
                Spacer()
                Button {
                    Task { await self.model.refreshAvailableIntelligenceModels() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .help("Refresh the local model list")
                }
                .buttonStyle(.borderless)
            }
            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                Text("Provider: Ollama (Local)")
                    .font(.callout.weight(.medium))
                Text("·").foregroundStyle(.secondary)
                Text("Privacy: Local only")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Text("Endpoint: 127.0.0.1:11434 (loopback — meeting content never leaves this Mac)")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Text("Model:")
                Picker("Model", selection: self.$model.meetingIntelligenceModel) {
                    ForEach(self.intelligenceModelOptions, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .frame(maxWidth: 340)
                if self.model.availableIntelligenceModels.isEmpty {
                    Text("(local Ollama unreachable — showing known local models)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(self.theme.palette.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.5), lineWidth: 1)
                )
        )
    }

    /// Model choices for the Meeting Intelligence picker: locally installed
    /// Ollama models (cloud ones filtered out) + the current selection.
    private var intelligenceModelOptions: [String] {
        var names = Set(self.model.availableIntelligenceModels.filter {
            !$0.lowercased().contains("cloud")
        })
        // Manual fallback for the two verified local candidates when Ollama
        // is unreachable at launch.
        names.formUnion(["gpt-oss:20b", "qwen3.8:27b-mlx"])
        names.insert(self.model.meetingIntelligenceModel)
        return names.sorted()
    }

    private func metadataCard(_ document: FluidVoiceMeoDocument) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
            GridRow {
                Text("Original file").foregroundStyle(.secondary)
                Text(document.meeting.source.originalFileName)
            }
            GridRow {
                Text("Size").foregroundStyle(.secondary)
                Text(ByteCountFormatter.string(fromByteCount: document.meeting.source.byteCount, countStyle: .file))
            }
            GridRow {
                Text("SHA-256").foregroundStyle(.secondary)
                Text(document.meeting.source.sha256)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
            GridRow {
                Text("Storage").foregroundStyle(.secondary)
                Label("Local only", systemImage: "lock.fill")
                    .foregroundStyle(Color.fluidGreen)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(self.theme.palette.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.5), lineWidth: 1)
                )
        )
    }

    /// Per-meeting speaker display-name editing (Step 9). Lists the distinct
    /// diarization speaker labels in first-appearance order; each has an
    /// inline rename field persisted on submit. An empty name clears the
    /// mapping and falls back to the raw label.
    private func speakersSection(_ document: FluidVoiceMeoDocument) -> some View {
        let labels = Self.distinctSpeakerLabels(in: document)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Speakers")
                .font(.title2.weight(.semibold))
            ForEach(labels, id: \.self) { label in
                HStack {
                    Text(label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 110, alignment: .leading)
                    TextField(
                        "Display name",
                        text: Binding(
                            get: { self.speakerRenameDrafts[label] ?? document.speakerNames[label] ?? "" },
                            set: { self.speakerRenameDrafts[label] = $0 }
                        )
                    )
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .onSubmit {
                        let draft = self.speakerRenameDrafts[label] ?? ""
                        Task {
                            await self.model.renameSpeaker(label, to: draft)
                            self.speakerRenameDrafts[label] = nil
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(self.theme.palette.cardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(self.theme.palette.cardBorder.opacity(0.5), lineWidth: 1)
                )
        )
    }

    /// Distinct diarization speaker labels in raw-transcript order of first
    /// appearance.
    private static func distinctSpeakerLabels(in document: FluidVoiceMeoDocument) -> [String] {
        var seen: Set<String> = []
        var order: [String] = []
        for artifact in document.transcripts where artifact.kind == .raw {
            for segment in artifact.segments {
                if let label = segment.speakerLabel, seen.insert(label).inserted {
                    order.append(label)
                }
            }
        }
        return order
    }

    private func transcriptSection(
        _ document: FluidVoiceMeoDocument,
        highlightedSegmentID: UUID?,
        jumpToSource: @escaping (UUID) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Transcripts")
                    .font(.title2.weight(.semibold))
                Spacer()
                if document.transcripts.contains(where: { $0.kind == .raw }),
                   !document.transcripts.contains(where: { $0.kind == .cleaned })
                {
                    if self.model.isCleaning {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Cleaning…")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Button {
                            Task { await self.model.createCleanTranscript() }
                        } label: {
                            Label("Create clean transcript", systemImage: "wand.and.stars")
                        }
                        .buttonStyle(.bordered)
                    }
                }
                if document.transcripts.contains(where: { $0.kind == .raw }) {
                    if self.model.isDiarizing {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Diarizing…")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Button {
                            Task { await self.model.diarizeSelectedMeeting() }
                        } label: {
                            Label("Diarize speakers", systemImage: "person.2.wave.2")
                        }
                        .buttonStyle(.bordered)
                        .disabled(document.transcripts.isEmpty)
                    }
                }
                if document.minutes.allSatisfy({ $0.meetingID != document.meeting.id }) {
                    if self.model.isGeneratingMinutes {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Generating minutes…")
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Button {
                            Task { await self.model.generateMeetingMinutes() }
                        } label: {
                            Label("Generate minutes", systemImage: "list.clipboard")
                        }
                        .buttonStyle(.bordered)
                        .disabled(document.transcripts.isEmpty)
                    }
                }
            }
            ForEach(document.transcripts) { artifact in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(artifact.kind == .raw ? "Raw transcript" : "Clean transcript")
                            .font(.headline)
                        if artifact.kind == .cleaned {
                            Text("\(artifact.segments.map(\.corrections.count).reduce(0, +)) correction(s)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    // LazyVStack keeps large (multi-hour) transcripts off
                    // the main-thread render path.
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(artifact.segments) { segment in
                            VStack(alignment: .leading, spacing: 2) {
                                if let speakerLabel = segment.speakerLabel {
                                    Text(document.displayName(forSpeakerLabel: speakerLabel))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Color.fluidGreen)
                                }
                                Text(Self.timeRangeLabel(segment))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(segment.text)
                                    .textSelection(.enabled)
                                if !segment.corrections.isEmpty {
                                    Text("\(segment.corrections.count) rule-based fix(es) · source \(segment.sourceSegmentIDs.count) segment(s)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                segment.id == highlightedSegmentID
                                    ? Color.accentColor.opacity(0.18)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6)
                            )
                            .id(segment.id)
                        }
                    }
                }
                .padding(16)
                .background(self.theme.palette.cardBackground, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private static func timeRangeLabel(_ segment: FluidVoiceMeoTranscriptSegment) -> String {
        func format(_ milliseconds: Int64) -> String {
            let totalSeconds = max(0, milliseconds) / 1_000
            let hours = totalSeconds / 3_600
            let minutes = (totalSeconds % 3_600) / 60
            let seconds = totalSeconds % 60
            if hours > 0 {
                return String(format: "%d:%02d:%02d", hours, minutes, seconds)
            }
            return String(format: "%d:%02d", minutes, seconds)
        }
        return "\(format(segment.startMilliseconds)) – \(format(segment.endMilliseconds))"
    }

    private func minutesSection(
        _ document: FluidVoiceMeoDocument,
        jumpToSource: @escaping (UUID) -> Void
    ) -> some View {
        let meetingMinutes = document.minutes.filter { $0.meetingID == document.meeting.id }
        guard !meetingMinutes.isEmpty else { return AnyView(EmptyView()) }
        return AnyView(
            VStack(alignment: .leading, spacing: 14) {
                Text("Minutes")
                    .font(.title2.weight(.semibold))
                ForEach(meetingMinutes) { minutes in
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Summary")
                            .font(.headline)
                        Text(minutes.summary)
                            .textSelection(.enabled)
                        if !minutes.decisions.isEmpty {
                            Text("Decisions")
                                .font(.headline)
                            ForEach(minutes.decisions) { decision in
                                HStack {
                                    Label(decision.summary, systemImage: "checkmark.circle")
                                        .textSelection(.enabled)
                                    Spacer()
                                    if let firstSource = decision.sourceSegmentIDs.first {
                                        Button {
                                            jumpToSource(firstSource)
                                        } label: {
                                            Label("Source", systemImage: "arrow.up.right.square")
                                                .labelStyle(.iconOnly)
                                        }
                                        .buttonStyle(.borderless)
                                        .help("Jump to source segment")
                                    }
                                }
                            }
                        }
                        if !minutes.actionItems.isEmpty {
                            Text("Action items")
                                .font(.headline)
                            ForEach(minutes.actionItems) { action in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Label(action.summary, systemImage: "arrow.right.circle")
                                            .textSelection(.enabled)
                                        Spacer()
                                        if let firstSource = action.sourceSegmentIDs.first {
                                            Button {
                                                jumpToSource(firstSource)
                                            } label: {
                                                Label("Source", systemImage: "arrow.up.right.square")
                                                    .labelStyle(.iconOnly)
                                            }
                                            .buttonStyle(.borderless)
                                            .help("Jump to source segment")
                                        }
                                    }
                                    HStack(spacing: 12) {
                                        if let owner = action.owner {
                                            Text("Owner: \(owner)")
                                        }
                                        if let deadline = action.deadline {
                                            Text("Deadline: \(deadline)")
                                        }
                                    }
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                }
                            }
                        }
                        if !minutes.openQuestions.isEmpty {
                            Text("Open questions")
                                .font(.headline)
                            ForEach(minutes.openQuestions, id: \.self) { question in
                                Label(question, systemImage: "questionmark.circle")
                                    .textSelection(.enabled)
                            }
                        }
                        Text("Model: \(minutes.model) · \(minutes.decisions.count) decision(s) · \(minutes.actionItems.count) action(s)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .background(self.theme.palette.cardBackground, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        )
    }

    private func status(for document: FluidVoiceMeoDocument) -> String {
        document.transcripts.isEmpty ? "Imported" : "\(document.transcripts.count) transcript(s)"
    }
}
