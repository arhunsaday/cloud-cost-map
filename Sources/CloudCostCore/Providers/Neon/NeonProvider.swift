import Foundation

/// Neon through its consumption API, which reports usage per project on paid
/// plans (Launch and up). Costs are estimated from the rates in `NeonPricing`.
/// Past months come as monthly totals, the running month by day.
public struct NeonProvider: CloudProvider {
    public let account: Account
    let client: RESTClient
    let organizationID: String?
    let pricing: NeonPricing

    public init(account: Account, credentials: CredentialStore, options: FetchOptions) throws {
        let key = try credentials.required("api_key", "API key", for: account)
        self.account = account
        organizationID = account.setting("org_id")
        pricing = options.pricing.neon
        client = RESTClient(baseURL: URL(string: "https://console.neon.tech/api/v2")!, headers: ["Authorization": "Bearer \(key)"])
    }

    public func validate() async throws {
        _ = try await organizations()
    }

    public func fetchReports(for periods: [BillingPeriod], progress: @escaping @Sendable (String) -> Void) async throws -> [CostReport] {
        progress("Reading organizations…")
        let organizations = try await organizations()
        guard !organizations.isEmpty else {
            throw ProviderError.invalidResponse("Neon reports usage on paid plans only (Launch and up), and this key sees no paid organization.")
        }
        let current = BillingPeriod(containing: .now, calendar: .utc)
        var names: [String: String] = [:]
        var projects: [JSONValue] = []
        for org in organizations {
            progress("Reading projects…")
            for p in try await pages("projects", key: "projects", limit: 400, ["org_id": org]) {
                if let id = p["id"].string { names[id] = p["name"].string }
            }
            progress("Reading usage…")
            if let oldest = periods.min(), oldest < current {
                projects += try await consumption(org: org, from: oldest.start(calendar: .utc), to: current.start(calendar: .utc), granularity: "monthly")
            }
            if periods.contains(current) {
                let tomorrow = Calendar.utc.startOfDay(for: .now).addingTimeInterval(86_400)
                projects += try await consumption(org: org, from: current.start(calendar: .utc), to: tomorrow, granularity: "daily")
            }
        }
        let attribution = NeonAttribution(pricing: pricing)
        return periods.map { attribution.report(accountID: account.id, period: $0, projects: projects, names: names) }
    }

    /// The organization set on the account, or every paid one the key sees.
    private func organizations() async throws -> [String] {
        if let organizationID { return [organizationID] }
        return try await client.json("users/me/organizations")["organizations"].array
            .filter { $0["plan"].string != "free" }
            .compactMap { $0["id"].string }
    }

    private func consumption(org: String, from: Date, to: Date, granularity: String) async throws -> [JSONValue] {
        try await pages("consumption_history/v2/projects", key: "projects", limit: 100, [
            "org_id": org, "from": from.iso8601, "to": to.iso8601, "granularity": granularity,
            "metrics": NeonAttribution.metrics.joined(separator: ","),
        ])
    }

    /// Every page of a cursor-paginated list.
    private func pages(_ path: String, key: String, limit: Int, _ parameters: [String: String]) async throws -> [JSONValue] {
        var out: [JSONValue] = []
        var cursor: String?
        repeat {
            var query = parameters.map { URLQueryItem(name: $0.key, value: $0.value) } + [URLQueryItem(name: "limit", value: String(limit))]
            if let cursor { query.append(URLQueryItem(name: "cursor", value: cursor)) }
            let page = try await client.json(path, query: query)
            let items = page[key].array
            out += items
            cursor = items.count == limit ? page["pagination"]["cursor"].string : nil
        } while cursor != nil
        return out
    }
}

/// Consumption per project → reports. Pure, tested against fixtures.
public struct NeonAttribution: Sendable {
    public let pricing: NeonPricing

    public init(pricing: NeonPricing = .init()) {
        self.pricing = pricing
    }

    static let metrics = [
        "compute_unit_seconds", "root_branch_bytes_month", "child_branch_bytes_month", "instant_restore_bytes_month",
        "snapshot_storage_bytes_month", "public_network_transfer_bytes", "private_network_transfer_bytes", "extra_branches_month",
    ]

    func computeRate(_ plan: String?) -> Double {
        plan == "launch" || plan == "agent" ? pricing.launchComputePerCUHour : pricing.scaleComputePerCUHour
    }

    /// Child branches a plan includes per project, besides the root branch.
    static func includedBranches(_ plan: String?) -> Double {
        plan == "launch" ? 9 : 24
    }

    public func report(accountID: UUID, period: BillingPeriod, projects: [JSONValue], names: [String: String],
                       generatedAt: Date = .now) -> CostReport {
        let calendar = Calendar.utc
        var charges: [UsageCharge] = []
        for project in projects {
            guard let id = project["project_id"].string else { continue }
            let name = names[id] ?? id
            let rows = project["periods"].array
                .flatMap { p in p["consumption"].array.map { (plan: p["period_plan"].string, row: $0) } }
                .compactMap { plan, row -> (plan: String?, row: JSONValue, start: Date, end: Date)? in
                    guard let start = row["timeframe_start"].string.flatMap({ try? Date($0, strategy: .iso8601) }),
                          let end = row["timeframe_end"].string.flatMap({ try? Date($0, strategy: .iso8601) }),
                          BillingPeriod(containing: start, calendar: calendar) == period else { return nil }
                    return (plan, row, start, end)
                }
                .sorted { $0.start < $1.start }

            var transferGB = 0.0
            for (plan, row, start, end) in rows {
                let hours = end.timeIntervalSince(start) / 3600
                let day = hours <= 24 ? calendar.component(.day, from: start) : nil
                var metric: [String: Double] = [:]
                for m in row["metrics"].array {
                    if let key = m["metric_name"].string { metric[key, default: 0] += m["value"].double ?? 0 }
                }
                func add(_ item: String, _ group: String, _ amount: Double) {
                    guard amount > 0 else { return }
                    charges.append(UsageCharge(projectID: id, projectName: name, service: "Postgres", item: item, group: group,
                                               amount: amount, day: day))
                }
                let gb = 1e9
                add("Compute", "compute", metric["compute_unit_seconds", default: 0] / 3600 * computeRate(plan))
                add("Storage", "storage", (metric["root_branch_bytes_month", default: 0] + metric["child_branch_bytes_month", default: 0]) / gb
                    * pricing.storagePerGBMonth)
                add("Instant restore", "storage", metric["instant_restore_bytes_month", default: 0] / gb * pricing.instantRestorePerGBMonth)
                add("Snapshots", "storage", metric["snapshot_storage_bytes_month", default: 0] / gb * pricing.snapshotsPerGBMonth)
                // The free transfer allowance applies per project and month, so a day is billed only for what crosses it.
                let before = max(0, transferGB - NeonPricing.freeTransferGB)
                transferGB += metric["public_network_transfer_bytes", default: 0] / gb
                add("Public transfer", "network", (max(0, transferGB - NeonPricing.freeTransferGB) - before) * pricing.publicTransferPerGB)
                add("Private transfer", "network", metric["private_network_transfer_bytes", default: 0] / gb * pricing.privateTransferPerGB)
                let extraBranchHours = max(0, metric["extra_branches_month", default: 0] - Self.includedBranches(plan) * hours)
                add("Extra branches", "other", extraBranchHours / NeonPricing.hoursPerMonth * pricing.extraBranchPerMonth)
            }
        }

        let branches = charges.filter { $0.item == "Extra branches" }.reduce(0) { $0 + $1.amount }
        return UsageReportBuilder.report(
            accountID: accountID, period: period, currency: "USD", charges: charges, isEstimate: true, generatedAt: generatedAt,
            findings: { _ in
                branches > 0 ? [Finding(kind: .review, title: "Extra branches",
                                        note: "Child branches beyond the plan's allowance are billed by the hour. Deleting merged preview branches stops it.",
                                        amount: branches)] : []
            },
            warnings: ["Estimated from usage and the rates in Settings → Pricing. Functions, AI Gateway and object storage are left out."])
    }
}
