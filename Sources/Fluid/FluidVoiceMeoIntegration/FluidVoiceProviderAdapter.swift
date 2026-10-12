import AVFoundation
import Foundation

enum FluidVoiceProviderAdapterError: LocalizedError {
    case cannotOpenSource
    case invalidSampleRate
    case bufferAllocationFailed
    case readFailed(String)

    var errorDescription: String? {
        switch self {
        case .cannotOpenSource:
            return "Could not open the meeting audio file."
        case .invalidSampleRate:
            return "The meeting audio file has an invalid sample rate."
        case .bufferAllocationFailed:
            return "Could not allocate an audio buffer."
        case let .readFailed(message):
            return "Could not read the meeting audio: \(message)"
        }
    }
}

/// Adapts an upstream `TranscriptionProvider` (Whisper, Parakeet, ...) to the
/// FluidVoice Meo `MeetingTranscriptionEngine` boundary. Reads the source file
/// in bounded chunks, transcribes each chunk, and rebases the backend's
/// chunk-relative segment timestamps onto the whole-file timeline.
struct FluidVoiceProviderAdapter: MeetingTranscriptionEngine {
    private let provider: TranscriptionProvider
    private let engineVersion: String?

    init(provider: TranscriptionProvider, engineVersion: String? = nil) {
        self.provider = provider
        self.engineVersion = engineVersion
    }

    var capabilities: MeetingTranscriptionCapabilities {
        MeetingTranscriptionCapabilities(
            supportsSegmentTimestamps: true,
            supportsLanguageHint: false,
            maxAudioMilliseconds: nil
        )
    }

    func transcribe(_ request: MeetingTranscriptionRequest) async throws -> MeetingTranscript {
        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: request.sourceURL)
        } catch {
            throw FluidVoiceProviderAdapterError.cannotOpenSource
        }

        let fileFormat = audioFile.processingFormat
        let fileSampleRate = fileFormat.sampleRate
        guard fileSampleRate > 0 else {
            throw FluidVoiceProviderAdapterError.invalidSampleRate
        }

        let targetSampleRate = 16_000.0
        let samplesPerChunk = Int((request.chunkDurationSeconds * targetSampleRate).rounded(.up))
        let resampleRatio = targetSampleRate / fileSampleRate
        let sourceFramesPerChunk = AVAudioFrameCount(
            max(1, Int((Double(samplesPerChunk) / resampleRatio).rounded(.up)))
        )

        var segments: [MeoMeetingTranscriptSegment] = []
        var detectedLanguage: String?
        var currentFrame: AVAudioFramePosition = 0

        while currentFrame < audioFile.length {
            let remainingFrames = AVAudioFrameCount(audioFile.length - currentFrame)
            let framesToRead = min(sourceFramesPerChunk, remainingFrames)

            let chunkStartMilliseconds = Int64((Double(currentFrame) / fileSampleRate * 1000).rounded())

            guard let buffer = AVAudioPCMBuffer(pcmFormat: fileFormat, frameCapacity: framesToRead) else {
                throw FluidVoiceProviderAdapterError.bufferAllocationFailed
            }
            audioFile.framePosition = currentFrame
            do {
                try audioFile.read(into: buffer, frameCount: framesToRead)
            } catch {
                throw FluidVoiceProviderAdapterError.readFailed(error.localizedDescription)
            }

            let samples = try AudioBufferConverter.monoSamples(from: buffer, targetSampleRate: targetSampleRate)

            if samples.count >= Int(targetSampleRate) {
                let chunkEndMilliseconds = Int64(
                    (Double(currentFrame + AVAudioFramePosition(framesToRead)) / fileSampleRate * 1000).rounded()
                )
                let result = try await self.provider.transcribe(samples)
                if detectedLanguage == nil {
                    detectedLanguage = result.language
                }
                if result.segments.isEmpty {
                    // Text-only providers (FluidAudio/Parakeet, Apple Speech, …)
                    // return transcribed text without segment timestamps. Do not
                    // drop the text: synthesize one deterministic segment that
                    // spans the chunk it was transcribed from. Never fabricate
                    // for empty text.
                    let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        segments.append(
                            MeoMeetingTranscriptSegment(
                                startMilliseconds: chunkStartMilliseconds,
                                endMilliseconds: chunkEndMilliseconds,
                                text: text
                            )
                        )
                    }
                } else {
                    for backendSegment in result.segments {
                        segments.append(
                            MeoMeetingTranscriptSegment(
                                startMilliseconds: chunkStartMilliseconds + backendSegment.startMilliseconds,
                                endMilliseconds: chunkStartMilliseconds + backendSegment.endMilliseconds,
                                text: backendSegment.text
                            )
                        )
                    }
                }
            }

            currentFrame += AVAudioFramePosition(framesToRead)
        }

        return MeetingTranscript(
            language: request.language,
            detectedLanguage: detectedLanguage,
            segments: segments,
            backend: MeetingTranscriptBackendMetadata(
                engine: self.provider.name,
                engineVersion: self.engineVersion,
                model: request.model
            )
        )
    }
}
