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
}
