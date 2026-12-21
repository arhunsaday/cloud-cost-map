import Foundation

/// Upstash Redis through the Developer API. Each database reports what it has
/// cost so far this month, plus its last days; there is no history, so only
/// the running month is fetched.
public struct UpstashProvider: CloudProvider {
    public let account: Account
    let client: RESTClient

    public init(account: Account, credentials: CredentialStore, options: FetchOptions) throws {
        guard let email = account.setting("email") else { throw ProviderError.missingCredential("email") }
        let key = try credentials.required("api_key", "API key", for: account)
        self.account = account
        let basic = Data("\(email):\(key)".utf8).base64EncodedString()
        client = RESTClient(baseURL: URL(string: "https://api.upstash.com/v2")!, headers: ["Authorization": "Basic \(basic)"])
    }

    public func validate() async throws {
        _ = try await databases()
    }

    public func fetchReports(for periods: [BillingPeriod], progress: @escaping @Sendable (String) -> Void) async throws -> [CostReport] {
        let current = BillingPeriod.current()
        guard periods.contains(current) else { return [] }
        progress("Listing databases…")
        let dbs = try await databases()
        progress("Reading \(dbs.count) database\(dbs.count == 1 ? "" : "s")…")
        let client = client
        let stats = try await withThrowingTaskGroup(of: (String, JSONValue).self) { group in
            for db in dbs {
                guard let id = db["database_id"].string else { continue }
                group.addTask { (id, try await client.json("redis/stats/\(id)")) }
            }
            var out: [String: JSONValue] = [:]
            for try await (id, s) in group { out[id] = s }
            return out
        }
        return [UpstashAttribution().report(accountID: account.id, period: current, databases: dbs, stats: stats)]
    }

    private func databases() async throws -> [JSONValue] {
        try await client.json("redis/databases", query: [.init(name: "credentials", value: "hide")]).array
    }
}

/// Databases and their stats → a report. Pure, tested against fixtures.
public struct UpstashAttribution: Sendable {
    public init() {}

    public func report(accountID: UUID, period: BillingPeriod, databases: [JSONValue], stats: [String: JSONValue],
                       generatedAt: Date = .now) -> CostReport {
        var charges: [UsageCharge] = []
        var idle: [String] = []
        for db in databases {
            guard let id = db["database_id"].string, let s = stats[id], let total = s["total_monthly_billing"].double, total > 0 else { continue }
            let name = db["database_name"].string ?? id
            func charge(_ amount: Double, day: Int?) -> UsageCharge {
                UsageCharge(projectID: id, projectName: name, service: "Redis", item: name, group: "db", amount: amount, day: day,
                            region: db["primary_region"].string ?? db["region"].string)
            }
            // Recent days of this month, then the rest of the month as one undated amount.
            var dated = 0.0
            for point in s["dailybilling"].array {
                guard let x = point["x"].string, let date = FOCUSDate(x), date.period == period,
                      let y = point["y"].double, y > 0 else { continue }
                charges.append(charge(y, day: date.day))
                dated += y
            }
            if total - dated > 0.000_1 { charges.append(charge(total - dated, day: nil)) }
            if (s["total_monthly_requests"].double ?? 1) == 0 { idle.append(UsageReportBuilder.projectNodeID(id)) }
        }
        return UsageReportBuilder.report(
            accountID: accountID, period: period, currency: "USD", charges: charges, generatedAt: generatedAt,
            findings: { views in
                let nodes = views.first?.root.children.filter { idle.contains($0.id) } ?? []
                guard !nodes.isEmpty else { return [] }
                return [Finding(kind: .reclaim, title: "Redis databases with no requests this month",
                                note: "They are billed for storage while nothing uses them. Export and delete the ones nobody needs.",
                                amount: nodes.reduce(0) { $0 + $1.cost }, viewID: CostView.project, nodeIDs: nodes.map(\.id))]
            },
            warnings: ["Upstash reports the running month only. Earlier months show the last figures this app saved during them."])
    }
}
