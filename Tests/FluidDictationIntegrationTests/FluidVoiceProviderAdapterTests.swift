import AVFoundation
@testable import FluidVoice_Debug
import Foundation
import Testing

@MainActor
private final class StubTranscriptionProvider: TranscriptionProvider {
    let name = "Stub"
    var isAvailable: Bool { true }
    var isReady: Bool { true }

    let segmentsPerChunk: [ASRTranscriptSegment]
    let detectedLanguage: String?
    private(set) var transcribeCallCount = 0

    init(segmentsPerChunk: [ASRTranscriptSegment], detectedLanguage: String? = "sk") {
        self.segmentsPerChunk = segmentsPerChunk
        self.detectedLanguage = detectedLanguage
    }

    func prepare(progressHandler: ((ModelPreparationProgress) -> Void)?) async throws {}

    func transcribe(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        self.transcribeCallCount += 1
        return ASRTranscriptionResult(
            text: "stub",
            confidence: 1.0,
            segments: self.segmentsPerChunk,
            language: self.detectedLanguage
        )
    }
}

@MainActor
struct FluidVoiceProviderAdapterTests {
@MainActor
private final class StubTextOnlyProvider: TranscriptionProvider {
    let name = "TextOnly"
    var isAvailable: Bool { true }
    var isReady: Bool { true }
    let text: String
    private(set) var transcribeCallCount = 0

    init(text: String) { self.text = text }

    func prepare(progressHandler: ((ModelPreparationProgress) -> Void)?) async throws {}

    func transcribe(_ samples: [Float]) async throws -> ASRTranscriptionResult {
        self.transcribeCallCount += 1
        return ASRTranscriptionResult(text: self.text, confidence: 0.9, segments: [], language: "sk")
    }
}

    @Test func rebasesChunkRelativeTimestampsAcrossChunks() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "FluidVoiceProviderAdapterTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceURL = directory.appending(path: "meeting.wav")
        try Self.writeSineWave(seconds: 6, to: sourceURL)

        let stub = StubTranscriptionProvider(segmentsPerChunk: [
            ASRTranscriptSegment(startMilliseconds: 0, endMilliseconds: 1_000, text: "A"),
            ASRTranscriptSegment(startMilliseconds: 1_000, endMilliseconds: 2_000, text: "B"),
        ])
        let adapter = FluidVoiceProviderAdapter(provider: stub, engineVersion: "0.1.2")
        let request = MeetingTranscriptionRequest(
            sourceURL: sourceURL,
            model: "whisper-large-v3-Q8_0.gguf",
            language: "sk",
            chunkDurationSeconds: 2
        )

        let transcript = try await adapter.transcribe(request)

        #expect(stub.transcribeCallCount == 3)
        #expect(transcript.segments.count == 6)
        #expect(transcript.language == "sk")
        #expect(transcript.detectedLanguage == "sk")
        #expect(transcript.backend.engine == "Stub")
        #expect(transcript.backend.engineVersion == "0.1.2")
        #expect(transcript.backend.model == "whisper-large-v3-Q8_0.gguf")

        // Chunk 0 (0ms offset)
        #expect(transcript.segments[0].startMilliseconds == 0)
        #expect(transcript.segments[0].endMilliseconds == 1_000)
        // Chunk 1 (2000ms offset)
        #expect(transcript.segments[2].startMilliseconds == 2_000)
        #expect(transcript.segments[2].endMilliseconds == 3_000)
        // Chunk 2 (4000ms offset)
        #expect(transcript.segments[4].startMilliseconds == 4_000)
        #expect(transcript.segments[4].endMilliseconds == 5_000)
    }

    @Test func reportsCapabilitiesAndPassesThroughEmptySegments() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "FluidVoiceProviderAdapterTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceURL = directory.appending(path: "meeting.wav")
        try Self.writeSineWave(seconds: 1, to: sourceURL)

        let stub = StubTranscriptionProvider(segmentsPerChunk: [])
        let adapter = FluidVoiceProviderAdapter(provider: stub)

        #expect(adapter.capabilities.supportsSegmentTimestamps)
        #expect(!adapter.capabilities.supportsLanguageHint)

        let request = MeetingTranscriptionRequest(
            sourceURL: sourceURL,
            model: "m",
            language: "sk",
            chunkDurationSeconds: 2
        )
        let transcript = try await adapter.transcribe(request)

        #expect(transcript.segments.isEmpty)
        #expect(transcript.language == "sk")
    }

    private static func writeSineWave(seconds: Int, to url: URL) throws {
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ) else {
            throw NSError(domain: "FluidVoiceProviderAdapterTests", code: 1)
        }
        let frameCount = AVAudioFrameCount(seconds * 16_000)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let channel = buffer.floatChannelData?[0]
        else {
            throw NSError(domain: "FluidVoiceProviderAdapterTests", code: 2)
        }
        buffer.frameLength = frameCount
        let sampleRate = 16_000.0
        for i in 0..<Int(frameCount) {
            let phase = 2.0 * Double.pi * 440.0 * Double(i) / sampleRate
            channel[i] = Float(sin(phase) * 0.1)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    // MARK: - Text-only provider regression (real-world hardening)

    @Test func textOnlyProviderProducesOneSynthesizedSegmentPerChunk() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "FluidVoiceProviderAdapterTests-textonly-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceURL = directory.appending(path: "meeting.wav")
        try Self.writeSineWave(seconds: 4, to: sourceURL)

        let stub = StubTextOnlyProvider(text: "Hello from a text-only engine.")
        let adapter = FluidVoiceProviderAdapter(provider: stub, engineVersion: "1.0")
        let request = MeetingTranscriptionRequest(
            sourceURL: sourceURL,
            model: "parakeet-tdt",
            language: "sk",
            chunkDurationSeconds: 2
        )

        let transcript = try await adapter.transcribe(request)

        #expect(stub.transcribeCallCount == 2)
        #expect(transcript.segments.count == 2)
        // One deterministic segment per chunk, spanning the chunk exactly.
        #expect(transcript.segments[0].startMilliseconds == 0)
        #expect(transcript.segments[0].endMilliseconds == 2_000)
        #expect(transcript.segments[0].text == "Hello from a text-only engine.")
        #expect(transcript.segments[1].startMilliseconds == 2_000)
        #expect(transcript.segments[1].endMilliseconds == 4_000)
        #expect(transcript.segments[1].text == "Hello from a text-only engine.")
        #expect(transcript.backend.engine == "TextOnly")
        #expect(transcript.backend.model == "parakeet-tdt")
    }

    @Test func textOnlyProviderWithEmptyTextNeverFabricatesSegments() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "FluidVoiceProviderAdapterTests-empty-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let sourceURL = directory.appending(path: "meeting.wav")
        try Self.writeSineWave(seconds: 4, to: sourceURL)

        let stub = StubTextOnlyProvider(text: "   ")
        let adapter = FluidVoiceProviderAdapter(provider: stub)
        let request = MeetingTranscriptionRequest(
            sourceURL: sourceURL,
            model: "parakeet-tdt",
            language: "sk",
            chunkDurationSeconds: 2
        )

        let transcript = try await adapter.transcribe(request)

        #expect(transcript.segments.isEmpty)
    }

}
