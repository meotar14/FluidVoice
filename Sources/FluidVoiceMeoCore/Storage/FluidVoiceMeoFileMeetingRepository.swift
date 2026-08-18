import CryptoKit
import Foundation

public enum FluidVoiceMeoStorageError: Error, Equatable, Sendable {
    case sourceIsNotRegularFile
    case meetingNotFound(UUID)
    case corruptDocument(UUID)
    case immutableSourceMismatch(UUID)
    case mediaNotFound(UUID)
    case mediaIsNotRegularFile(UUID)
    case cannotDeleteOutsideStore(UUID)
}

public actor FluidVoiceMeoFileMeetingRepository {
    public static let documentFileName = "document.json"
    public static let mediaDirectoryName = "media"

    public let rootURL: URL

    private let fileManager: FileManager

    public init(rootURL: URL, fileManager: FileManager = .default) {
        self.rootURL = rootURL.standardizedFileURL
        self.fileManager = fileManager
    }

    public func prepare() throws {
        try self.createPrivateDirectory(at: self.rootURL)
        try self.createPrivateDirectory(at: self.meetingsURL)
        try self.removeInterruptedImports()
    }

    public func importMedia(
        at sourceURL: URL,
        title: String,
        kind: FluidVoiceMeoMediaSource.Kind = .importedFile,
        createdAt: Date = Date()
    ) throws -> FluidVoiceMeoDocument {
        try self.prepare()
        try self.validateImportSource(sourceURL)

        let importID = UUID()
        let stagingURL = self.rootURL.appending(path: ".staging-\(importID.uuidString)", directoryHint: .isDirectory)
        try self.createPrivateDirectory(at: stagingURL)

        do {
            let mediaDirectoryURL = stagingURL.appending(path: Self.mediaDirectoryName, directoryHint: .isDirectory)
            try self.createPrivateDirectory(at: mediaDirectoryURL)
            let storedMediaURL = mediaDirectoryURL.appending(path: self.storedMediaFileName(originalFileName: sourceURL.lastPathComponent))
            try self.fileManager.copyItem(at: sourceURL, to: storedMediaURL)
            try self.setPrivateFilePermissions(at: storedMediaURL)

            let sourceHash = try Self.sha256(of: storedMediaURL)
            if let existing = try self.findDocument(sourceSHA256: sourceHash) {
                try self.fileManager.removeItem(at: stagingURL)
                return existing
            }

            let byteCount = try storedMediaURL.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            let meeting = FluidVoiceMeoMeeting(
                id: importID,
                title: title,
                createdAt: createdAt,
                source: FluidVoiceMeoMediaSource(
                    kind: kind,
                    originalFileName: sourceURL.lastPathComponent,
                    sha256: sourceHash,
                    byteCount: Int64(byteCount)
                )
            )
            let document = try FluidVoiceMeoDocument(meeting: meeting)
            try self.write(document, to: stagingURL.appending(path: Self.documentFileName))

            let destinationURL = self.meetingDirectoryURL(for: meeting.id)
            try self.fileManager.moveItem(at: stagingURL, to: destinationURL)
            return document
        } catch {
            if self.fileManager.fileExists(atPath: stagingURL.path) {
                try? self.fileManager.removeItem(at: stagingURL)
            }
            throw error
        }
    }

    public func loadDocument(id: UUID) throws -> FluidVoiceMeoDocument {
        let documentURL = self.meetingDirectoryURL(for: id).appending(path: Self.documentFileName)
        guard self.fileManager.fileExists(atPath: documentURL.path) else {
            throw FluidVoiceMeoStorageError.meetingNotFound(id)
        }
        do {
            return try self.decodeDocument(at: documentURL)
        } catch {
            throw FluidVoiceMeoStorageError.corruptDocument(id)
        }
    }

    public func save(_ document: FluidVoiceMeoDocument) throws {
        try document.validate()
        let existing = try self.loadDocument(id: document.meeting.id)
        guard existing.meeting.source == document.meeting.source else {
            throw FluidVoiceMeoStorageError.immutableSourceMismatch(document.meeting.id)
        }
        let documentURL = self.meetingDirectoryURL(for: document.meeting.id).appending(path: Self.documentFileName)
        try self.write(document, to: documentURL)
    }

    public func listDocuments() throws -> [FluidVoiceMeoDocument] {
        try self.prepare()
        return try self.meetingDirectoryURLs().map { directoryURL in
            guard let id = UUID(uuidString: directoryURL.lastPathComponent) else {
                throw FluidVoiceMeoStorageError.corruptDocument(UUID())
            }
            return try self.loadDocument(id: id)
        }.sorted { $0.meeting.createdAt > $1.meeting.createdAt }
    }

    public func meetingDirectoryURL(for id: UUID) -> URL {
        self.meetingsURL.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    /// Resolves the stored original source media file for a meeting document.
    /// The name is derived deterministically from the original file name, so no
    /// directory listing is required. Throws when the file is missing or is not
    /// a regular file (e.g. replaced by a symlink).
    public func storedMediaURL(for document: FluidVoiceMeoDocument) throws -> URL {
        let mediaDirectoryURL = self.meetingDirectoryURL(for: document.meeting.id)
            .appending(path: Self.mediaDirectoryName, directoryHint: .isDirectory)
        let mediaURL = mediaDirectoryURL
            .appending(path: self.storedMediaFileName(originalFileName: document.meeting.source.originalFileName))
        guard self.fileManager.fileExists(atPath: mediaURL.path) else {
            throw FluidVoiceMeoStorageError.mediaNotFound(document.meeting.id)
        }
        let values = try mediaURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw FluidVoiceMeoStorageError.mediaIsNotRegularFile(document.meeting.id)
        }
        return mediaURL
    }

    /// Deletes a meeting: its document.json, its managed stored media and the
    /// meeting directory itself. Operates strictly inside the managed store —
    /// the user's original import source (outside the store) is never touched,
    /// and symlinks inside the store are removed as links, never followed.
    /// Deleting a meeting that does not exist is a safe no-op.
    public func deleteMeeting(id: UUID) throws {
        let meetingDirectoryURL = self.meetingDirectoryURL(for: id)
        let meetingsRoot = self.meetingsURL.standardizedFileURL.path

        // Defense in depth: the resolved directory must live directly inside
        // the managed meetings root and its name must be the meeting UUID.
        let standardized = meetingDirectoryURL.standardizedFileURL.path
        guard standardized.hasPrefix(meetingsRoot + "/") else {
            throw FluidVoiceMeoStorageError.cannotDeleteOutsideStore(id)
        }
        guard UUID(uuidString: meetingDirectoryURL.lastPathComponent) != nil else {
            throw FluidVoiceMeoStorageError.cannotDeleteOutsideStore(id)
        }

        guard self.fileManager.fileExists(atPath: meetingDirectoryURL.path) else {
            return // safe no-op for a nonexistent meeting
        }

        let documentURL = meetingDirectoryURL.appending(path: Self.documentFileName)
        let mediaDirectoryURL = meetingDirectoryURL.appending(path: Self.mediaDirectoryName, directoryHint: .isDirectory)

        try self.removeIfExists(documentURL)
        try self.removeIfExists(mediaDirectoryURL)
        try self.removeIfExists(meetingDirectoryURL)
    }

    private func removeIfExists(_ url: URL) throws {
        guard self.fileManager.fileExists(atPath: url.path) else { return }
        try self.fileManager.removeItem(at: url)
    }

    private var meetingsURL: URL {
        self.rootURL.appending(path: "meetings", directoryHint: .isDirectory)
    }

    private func validateImportSource(_ sourceURL: URL) throws {
        let values = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw FluidVoiceMeoStorageError.sourceIsNotRegularFile
        }
    }

    private func storedMediaFileName(originalFileName: String) -> String {
        let fileExtension = (originalFileName as NSString)
            .pathExtension
            .lowercased()
            .filter { $0.isASCII && $0.isLetter || $0.isNumber }
        return fileExtension.isEmpty ? "original" : "original.\(fileExtension)"
    }

    private func createPrivateDirectory(at url: URL) throws {
        try self.fileManager.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try self.fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private func setPrivateFilePermissions(at url: URL) throws {
        try self.fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func write(_ document: FluidVoiceMeoDocument, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(document)
        try data.write(to: url, options: .atomic)
        try self.setPrivateFilePermissions(at: url)
    }

    private func decodeDocument(at url: URL) throws -> FluidVoiceMeoDocument {
        try JSONDecoder().decode(FluidVoiceMeoDocument.self, from: Data(contentsOf: url))
    }

    private func findDocument(sourceSHA256: String) throws -> FluidVoiceMeoDocument? {
        for directoryURL in try self.meetingDirectoryURLs() {
            let documentURL = directoryURL.appending(path: Self.documentFileName)
            guard let document = try? self.decodeDocument(at: documentURL) else { continue }
            if document.meeting.source.sha256 == sourceSHA256 {
                return document
            }
        }
        return nil
    }

    private func meetingDirectoryURLs() throws -> [URL] {
        try self.fileManager.contentsOfDirectory(
            at: self.meetingsURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ).filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                && UUID(uuidString: url.lastPathComponent) != nil
        }
    }

    private func removeInterruptedImports() throws {
        let children = try self.fileManager.contentsOfDirectory(
            at: self.rootURL,
            includingPropertiesForKeys: nil,
            options: []
        )
        for child in children where child.lastPathComponent.hasPrefix(".staging-") {
            try self.fileManager.removeItem(at: child)
        }
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
