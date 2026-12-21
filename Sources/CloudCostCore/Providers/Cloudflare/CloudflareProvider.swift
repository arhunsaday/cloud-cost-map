import Foundation

/// Cloudflare through the billable usage API (`/accounts/{id}/billable-usage`):
/// metered usage per day, product and zone. Subscriptions (Workers Paid, Pro
/// zones) are not in it, so the user can add them as a monthly amount.
public struct CloudflareProvider: CloudProvider {
    /// Settings key of the monthly plans amount, in USD.
    public static let plansKey = "monthly_plans"

    public let account: Account
    let client: RESTClient
    let accountTag: String
    let plans: Double
    let options: FetchOptions

    public init(account: Account, credentials: CredentialStore, options: FetchOptions) throws {
        let token = try credentials.required("token", "API token", for: account)
        guard let tag = account.setting("account_id") else { throw ProviderError.missingCredential("account ID") }
        self.account = account
        self.options = options
        accountTag = tag
        plans = account.setting(Self.plansKey).flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) } ?? 0
        client = RESTClient(baseURL: URL(string: "https://api.cloudflare.com/client/v4")!, headers: ["Authorization": "Bearer \(token)"])
    }

    public func validate() async throws {
        _ = try await usage(.current())
    }

    public func fetchReports(for periods: [BillingPeriod], progress: @escaping @Sendable (String) -> Void) async throws -> [CostReport] {
        progress("Reading billable usage…")
        let rows = try await withThrowingTaskGroup(of: [JSONValue].self) { group in
            for period in periods { group.addTask { try await usage(period) } }
            var all: [JSONValue] = []
            for try await rows in group { all += rows }
            return all
        }
        return CloudflareAttribution(plans: plans, environments: options.environments)
            .reports(accountID: account.id, periods: periods, rows: rows)
    }

    /// One calendar month. The range has to contain the billing anchor day,
    /// which any whole month does; rows of other months are dropped later.
    private func usage(_ period: BillingPeriod) async throws -> [JSONValue] {
        let lastDay = min(period.end(calendar: .utc).addingTimeInterval(-1), .now)
        let format = Date.ISO8601FormatStyle(timeZone: .gmt).year().month().day()
        let json = try await client.json("accounts/\(accountTag)/billable-usage", query: [
            .init(name: "from", value: period.start(calendar: .utc).formatted(format)), .init(name: "to", value: lastDay.formatted(format)),
        ])
        guard json["success"].bool != false else {
            throw ProviderError.invalidResponse(json["errors"].array.first?["message"].string ?? "billable usage")
        }
        return json["result"].array
    }
}

/// Billable usage rows → reports. Pure, tested against fixtures.
public struct CloudflareAttribution: Sendable {
    public let plans: Double
    public let environments: EnvironmentClassifier

    public init(plans: Double = 0, environments: EnvironmentClassifier = .default) {
        self.plans = plans
        self.environments = environments
    }

    public func reports(accountID: UUID, periods: [BillingPeriod], rows: [JSONValue], generatedAt: Date = .now) -> [CostReport] {
        let currency = rows.lazy.compactMap { $0["BillingCurrency"].string }.first ?? "USD"
        // Months are fetched separately, but a range can return days of a neighbouring cycle: keep each row once.
        var seen = Set<JSONValue>()
        let unique = rows.filter { seen.insert($0).inserted }
        let byPeriod = Dictionary(grouping: unique.compactMap(Self.charge), by: \.period)
        return periods.map { period in
            var charges = byPeriod[period]?.map(\.charge) ?? []
            if plans > 0 {
                charges.append(UsageCharge(projectID: "", projectName: "Account-wide", service: "Plans", item: "Monthly plans",
                                           group: "other", amount: plans, isFixed: true))
            }
            return UsageReportBuilder.report(accountID: accountID, period: period, currency: currency, charges: charges,
                                             environments: environments, generatedAt: generatedAt)
        }
    }

    static func charge(_ row: JSONValue) -> (period: BillingPeriod, charge: UsageCharge)? {
        guard let start = row["ChargePeriodStart"].string, let date = FOCUSDate(start),
              let amount = row["BilledCost"].double ?? row["ContractedCost"].double, amount != 0 else { return nil }
        let service = row["ServiceName"].string ?? "Cloudflare"
        let family = row["ServiceFamilyName"].string ?? service
        let zone = row["ZoneName"].string ?? ""
        return (date.period, UsageCharge(projectID: zone.isEmpty ? "" : row["ZoneId"].string ?? zone,
                                         projectName: zone.isEmpty ? "Account-wide" : zone,
                                         service: family, item: service, group: group(family), amount: amount, day: date.day))
    }

    static func group(_ family: String) -> String {
        let f = family.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { f.contains($0) } }
        if has(["workers ai", "ai gateway", "vectorize", "autorag", "ai search"]) { return "ai" }
        if has(["d1", "hyperdrive", "database"]) { return "db" }
        if has(["r2", "kv", "durable object", "storage", "queues", "images"]) { return "storage" }
        if has(["workers", "pages", "containers", "browser", "workflows"]) { return "compute" }
        if has(["argo", "load balanc", "spectrum", "stream", "tunnel", "cdn", "dns", "waf", "bot"]) { return "network" }
        return "other"
    }
}
