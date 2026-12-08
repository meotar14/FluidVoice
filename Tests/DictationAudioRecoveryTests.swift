import Foundation

// Minimal doubles so the production store compiles without the app.
enum AppSupportNamespace { static let folderName = "FluidVoiceMeo/App" }
struct TranscriptionHistoryEntry {
    let id: UUID
    let timestamp: Date
    let rawText: String
    let processedText: String
    let appName: String
    let audio: DictationAudioMetadata?
}

@main
enum DictationAudioRecoveryTests {
    static func main() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("fluidvoice-recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let store = DictationAudioHistoryStore(baseDirectory: base)

        // Two seconds of audio at 16 kHz mono must come back as a readable WAV.
        let samples = [Float](repeating: 0.25, count: 32_000)
        let snapshot = DictationAudioSnapshot(samples: samples, sampleRate: 16_000, channels: 1)
        let url = try store.saveRecovered(snapshot: snapshot, timestamp: Date(timeIntervalSince1970: 0))

        precondition(url.pathExtension == "wav", "recovered file must be a wav")
        precondition(url.path.contains("/RecoveredDictation/"), "must not use the history folder")
        precondition(!url.path.contains("/DictationAudioHistory/"), "orphan cleanup would delete it there")
        let data = try Data(contentsOf: url)
        precondition(data.count == 44 + 32_000 * 2, "44-byte header plus 16-bit samples, got \(data.count)")
        precondition(String(decoding: data.prefix(4), as: UTF8.self) == "RIFF", "missing RIFF header")
        precondition(String(decoding: data[8..<12], as: UTF8.self) == "WAVE", "missing WAVE tag")

        // Two rescues in the same second must not overwrite each other.
        let second = try store.saveRecovered(snapshot: snapshot, timestamp: Date(timeIntervalSince1970: 0))
        precondition(second != url, "file names must be unique")
        print("DictationAudioRecoveryTests passed")
    }
}
