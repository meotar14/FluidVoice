@testable import FluidVoice_Debug
import Foundation
import Testing

@MainActor
struct FluidVoiceMeoViewModelTests {
    @Test func importedMeetingSurvivesViewModelReload() async throws {
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "FluidVoiceMeoViewModelTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: rootURL) }
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        let sourceURL = rootURL.appending(path: "porada.m4a")
        try Data("audio fixture".utf8).write(to: sourceURL)
        let repository = FluidVoiceMeoFileMeetingRepository(
            rootURL: rootURL.appending(path: "store", directoryHint: .isDirectory)
        )
        let firstModel = FluidVoiceMeoViewModel(repository: repository)

        await firstModel.importMedia(at: sourceURL)

        let importedID = try #require(firstModel.selectedMeetingID)
        let reloadedModel = FluidVoiceMeoViewModel(repository: repository)
        await reloadedModel.load()
        #expect(reloadedModel.documents.count == 1)
        #expect(reloadedModel.selectedMeetingID == importedID)
        #expect(reloadedModel.selectedDocument?.meeting.title == "porada")
    }
}
