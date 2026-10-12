import Foundation

/// FluidVoice Meo product policy for inherited analytics/telemetry.
///
/// Meo is local-first: inherited upstream analytics must never initialize or
/// transmit by default. The policy is derived from the product identity
/// (bundle identifier), so it holds for every Meo build regardless of the
/// mutable user preference (`SettingsStore.shareAnonymousAnalytics`).
enum FluidVoiceMeoProductPolicy {
    /// Upstream FluidVoice bundle identifier — the only identity that keeps
    /// upstream analytics behavior.
    static let upstreamBundleIdentifier = "com.FluidApp.app"

    /// Whether inherited analytics/telemetry may run for a given bundle
    /// identity. Unknown or missing identities fail closed (OFF).
    static func analyticsEnabled(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return bundleIdentifier == self.upstreamBundleIdentifier
    }

    /// Policy for the running process.
    static var analyticsEnabled: Bool {
        self.analyticsEnabled(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    /// Whether the inherited upstream self-update mechanism (SimpleUpdater)
    /// may replace this bundle. SimpleUpdater downloads the UPSTREAM
    /// `altic-dev/Fluid-oss` release and swaps it over `Bundle.main`, so it
    /// must never run under a Meo product identity — it would overwrite the
    /// Meo build with the upstream app. Only the upstream bundle keeps the
    /// upstream updater. Unknown/missing identities fail closed (disabled).
    static func upstreamUpdateAllowed(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return bundleIdentifier == self.upstreamBundleIdentifier
    }

    /// Policy for the running process.
    static var upstreamUpdateAllowed: Bool {
        self.upstreamUpdateAllowed(bundleIdentifier: Bundle.main.bundleIdentifier)
    }
}

/// Application Support folder for data inherited from upstream FluidVoice
/// (history database, dictation audio, FluidMeet sessions, search index, dictionaries).
///
/// The upstream identity keeps `FluidVoice`. Every other identity (fail closed) uses
/// `FluidVoiceMeo/App`, so an independently installed upstream app never shares or
/// overwrites Meo data. The first use under a Meo identity copies the upstream-named
/// folder once (APFS clone, never moved or deleted) so existing Meo data is kept.
enum AppSupportNamespace {
    static let upstreamFolderName = "FluidVoice"
    static let meoFolderName = "FluidVoiceMeo/App"

    static func folderName(bundleIdentifier: String?) -> String {
        bundleIdentifier == FluidVoiceMeoProductPolicy.upstreamBundleIdentifier
            ? self.upstreamFolderName
            : self.meoFolderName
    }

    /// Folder name for the running product. Triggers the one-time migration first.
    static var folderName: String {
        // Test hosts get their own folder so tests never create files in (or block the
        // one-time migration into) the real Meo data folder.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return self.xctestFolderName
        }
        _ = self.migrationResult
        return self.folderName(bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    static let xctestFolderName = "FluidVoiceMeo/XCTestApp"

    private static let migrationResult: Bool = {
        // Test hosts must not copy the developer's real data.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              AppSupportNamespace.folderName(bundleIdentifier: Bundle.main.bundleIdentifier) == AppSupportNamespace.meoFolderName,
              let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return false }
        return AppSupportNamespace.migrateIfNeeded(base: base)
    }()

    /// Copies `<base>/FluidVoice` to `<base>/FluidVoiceMeo/App` when the destination is absent.
    /// Copies into a sibling temp folder and renames, so a crash never leaves a half-built
    /// destination that would look migrated.
    @discardableResult
    static func migrateIfNeeded(base: URL, fileManager: FileManager = .default) -> Bool {
        let source = base.appendingPathComponent(self.upstreamFolderName, isDirectory: true)
        let destination = base.appendingPathComponent(self.meoFolderName, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard !fileManager.fileExists(atPath: destination.path),
              fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory), isDirectory.boolValue
        else { return false }
        let staging = destination.deletingLastPathComponent().appendingPathComponent("App.migrating", isDirectory: true)
        do {
            try fileManager.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fileManager.removeItem(at: staging)
            try fileManager.copyItem(at: source, to: staging)
            try fileManager.moveItem(at: staging, to: destination)
            return true
        } catch {
            try? fileManager.removeItem(at: staging)
            return false
        }
    }
}
