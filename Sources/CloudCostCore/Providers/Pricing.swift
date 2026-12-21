import Foundation

/// List prices for providers whose API reports usage but not cost. Editable in
/// Settings, since they change more often than the app.
public struct ProviderPricing: Codable, Sendable, Hashable {
    public var railway: RailwayPricing
    public var supabase: SupabasePricing
    public var neon: NeonPricing

    public init(railway: RailwayPricing = .init(), supabase: SupabasePricing = .init(), neon: NeonPricing = .init()) {
        self.railway = railway
        self.supabase = supabase
        self.neon = neon
    }

    public static let `default` = ProviderPricing()
}

/// USD, from railway.com/pricing. Railway bills per minute; these are the
/// monthly equivalents it publishes (30-day month).
public struct RailwayPricing: Codable, Sendable, Hashable {
    public var vcpuPerMonth = 20.0
    public var memoryGBPerMonth = 10.0
    public var volumeGBPerMonth = 0.15
    public var backupGBPerMonth = 0.15
    public var egressPerGB = 0.05
    /// Plan fees, each of which includes the same amount of usage.
    public var hobbyPlan = 5.0
    public var proPlan = 20.0

    public init() {}

    static let minutesPerMonth = 30.0 * 24 * 60
}

/// USD, from supabase.com/pricing. Compute add-ons report their own prices
/// through the API; plan fees and the compute credit do not.
public struct SupabasePricing: Codable, Sendable, Hashable {
    public var proPlan = 25.0
    public var teamPlan = 599.0
    /// Compute credit that paid plans include each month.
    public var computeCredit = 10.0
    /// Hourly price of Micro compute, assumed when a project on a paid plan lists no compute add-on.
    public var microComputeHourly = 0.01344

    public init() {}
}

/// USD, from neon.com/docs/introduction/usage-calculations. The Agent plan pays
/// the Launch compute rate; Business and Enterprise pay the Scale rates.
public struct NeonPricing: Codable, Sendable, Hashable {
    public var launchComputePerCUHour = 0.106
    public var scaleComputePerCUHour = 0.222
    public var storagePerGBMonth = 0.35
    public var instantRestorePerGBMonth = 0.20
    public var snapshotsPerGBMonth = 0.09
    /// Beyond `freeTransferGB` per project and month.
    public var publicTransferPerGB = 0.09
    public var privateTransferPerGB = 0.01
    /// Each child branch beyond the plan's allowance, per month.
    public var extraBranchPerMonth = 1.50

    public init() {}

    static let freeTransferGB = 500.0
    static let hoursPerMonth = 744.0
}
