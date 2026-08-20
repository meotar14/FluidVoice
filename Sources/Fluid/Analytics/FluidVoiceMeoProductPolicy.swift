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
