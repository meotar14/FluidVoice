#if SWIFT_PACKAGE
@testable import FluidVoiceMeoCore
#else
@testable import FluidVoice_Debug
#endif
import Foundation
import Testing

/// Product-identity isolation tests: FluidVoice Meo and upstream FluidVoice
/// must not share their application-owned Keychain namespace, and Meo must
/// disable inherited analytics/telemetry by product policy.
struct ProductIdentityIsolationTests {
    // MARK: - Keychain namespace isolation

    @Test func meoBundleUsesIsolatedKeychainService() {
        let service = KeychainNamespace.service(bundleIdentifier: "com.fluidvoicemeo.app")
        #expect(service == "com.fluidvoicemeo.provider-api-keys")
        #expect(service != KeychainNamespace.upstreamService)
    }

    @Test func upstreamBundleKeepsUpstreamKeychainService() {
        let service = KeychainNamespace.service(bundleIdentifier: "com.FluidApp.app")
        #expect(service == "com.fluidvoice.provider-api-keys")
    }

    @Test func unknownOrMissingBundleFailsClosedToMeoNamespace() {
        #expect(KeychainNamespace.service(bundleIdentifier: nil) == KeychainNamespace.meoService)
        #expect(KeychainNamespace.service(bundleIdentifier: "com.example.unknown") == KeychainNamespace.meoService)
    }

    @Test func meoAndUpstreamKeychainNamespacesAreDisjoint() {
        #expect(KeychainNamespace.meoService != KeychainNamespace.upstreamService)
        #expect(KeychainNamespace.meoService.hasPrefix("com.fluidvoicemeo"))
        #expect(KeychainNamespace.upstreamService == "com.fluidvoice.provider-api-keys")
    }

    // MARK: - Conservative credential migration

    @Test func keychainMigrationCopiesOnlyMissingProviders() {
        let result = KeychainMigration.mergeUpstreamKeys(
            ["openai": "upstream-key", "anthropic": "upstream-anthropic"],
            into: ["anthropic": "meo-anthropic", "ollama": "meo-ollama"]
        )
        #expect(result.merged == ["openai": "upstream-key", "anthropic": "meo-anthropic", "ollama": "meo-ollama"])
        #expect(result.addedProviderIDs == ["openai"])
    }

    @Test func keychainMigrationNeverOverwritesExistingMeoCredentials() {
        let result = KeychainMigration.mergeUpstreamKeys(
            ["openai": "upstream-key"],
            into: ["openai": "meo-key"]
        )
        #expect(result.merged["openai"] == "meo-key")
        #expect(result.addedProviderIDs.isEmpty)
    }

    @Test func keychainMigrationWithEmptyUpstreamChangesNothing() {
        let current = ["openai": "meo-key"]
        let result = KeychainMigration.mergeUpstreamKeys([:], into: current)
        #expect(result.merged == current)
        #expect(result.addedProviderIDs.isEmpty)
    }

    @Test func keychainMigrationDoesNotModifySourceDictionary() {
        let upstream = ["openai": "upstream-key"]
        let result = KeychainMigration.mergeUpstreamKeys(upstream, into: [:])
        #expect(upstream == ["openai": "upstream-key"])
        #expect(result.merged == upstream)
    }

    // MARK: - Analytics / telemetry product policy

    @Test func meoBundleDisablesAnalyticsByPolicy() {
        #expect(FluidVoiceMeoProductPolicy.analyticsEnabled(bundleIdentifier: "com.fluidvoicemeo.app") == false)
        #expect(!FluidVoiceMeoProductPolicy.analyticsEnabled)
    }

    @Test func upstreamBundleKeepsUpstreamAnalyticsBehavior() {
        #expect(FluidVoiceMeoProductPolicy.analyticsEnabled(bundleIdentifier: "com.FluidApp.app") == true)
    }

    @Test func unknownOrMissingBundleDisablesAnalytics() {
        #expect(FluidVoiceMeoProductPolicy.analyticsEnabled(bundleIdentifier: nil) == false)
        #expect(FluidVoiceMeoProductPolicy.analyticsEnabled(bundleIdentifier: "com.example.unknown") == false)
    }

    // MARK: - Application Support namespace

    @Test func appSupportFolderIsIsolatedAndFailsClosed() {
        #expect(AppSupportNamespace.folderName(bundleIdentifier: "com.FluidApp.app") == "FluidVoice")
        #expect(AppSupportNamespace.folderName(bundleIdentifier: "com.fluidvoicemeo.app") == "FluidVoiceMeo/App")
        #expect(AppSupportNamespace.folderName(bundleIdentifier: nil) == "FluidVoiceMeo/App")
    }

    @Test func appSupportMigrationCopiesOnceAndKeepsSource() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("meo-appsupport-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let source = base.appendingPathComponent("FluidVoice/Meetings", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: source.appendingPathComponent("x.json"))

        #expect(AppSupportNamespace.migrateIfNeeded(base: base) == true)
        let copied = base.appendingPathComponent("FluidVoiceMeo/App/Meetings/x.json")
        #expect(fm.fileExists(atPath: copied.path))
        #expect(fm.fileExists(atPath: source.appendingPathComponent("x.json").path))

        // A second run never overwrites what the Meo namespace has since changed.
        try Data("changed".utf8).write(to: copied)
        #expect(AppSupportNamespace.migrateIfNeeded(base: base) == false)
        #expect(try String(contentsOf: copied, encoding: .utf8) == "changed")
    }

    @Test func appSupportMigrationDoesNothingWithoutUpstreamFolder() {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("meo-empty-\(UUID().uuidString)")
        #expect(AppSupportNamespace.migrateIfNeeded(base: base) == false)
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("FluidVoiceMeo").path))
    }
}
