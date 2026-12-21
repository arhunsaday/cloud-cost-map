import Foundation

/// Railway through its public GraphQL API. Railway reports usage (vCPU and
/// memory minutes, egress, volume and backup GB-minutes), not cost, so costs
/// are estimated from the list prices in `RailwayPricing`.
public struct RailwayProvider: CloudProvider {
    public let account: Account
    let client: RESTClient
    let workspaceID: String?
    let options: FetchOptions

    /// Railway rejects more than 16 concurrent usage queries per client. Staying
    /// well under it leaves room for several Railway accounts refreshing at once.
    static let maxConcurrentUsageQueries = 4

    public init(account: Account, credentials: CredentialStore, options: FetchOptions) throws {
        let token = try credentials.required("token", "API token", for: account)
        self.account = account
        self.options = options
        workspaceID = account.setting("workspace_id")
        client = RESTClient(baseURL: URL(string: "https://backboard.railway.com/graphql/v2")!, headers: ["Authorization": "Bearer \(token)"])
    }

    public func validate() async throws {
        _ = try await workspaces()
    }

    public func fetchReports(for periods: [BillingPeriod], progress: @escaping @Sendable (String) -> Void) async throws -> [CostReport] {
        progress("Reading workspaces…")
        let workspaces = try await workspaces()
        progress("Reading usage…")
        let queries = workspaces.compactMap { $0["id"].string }.flatMap { id in periods.map { (id, $0) } }
        let usage = try await withThrowingTaskGroup(of: (String, BillingPeriod, [JSONValue]).self) { group in
            var out: [BillingPeriod: [String: [JSONValue]]] = [:]
            for (index, (id, period)) in queries.enumerated() {
                if index >= Self.maxConcurrentUsageQueries, let (done, donePeriod, rows) = try await group.next() {
                    out[donePeriod, default: [:]][done] = rows
                }
                group.addTask { (id, period, try await self.usage(workspace: id, period: period)) }
            }
            for try await (id, period, rows) in group { out[period, default: [:]][id] = rows }
            return out
        }
        let attribution = RailwayAttribution(pricing: options.pricing.railway, environments: options.environments)
        return periods.map { attribution.report(accountID: account.id, period: $0, workspaces: workspaces, usage: usage[$0] ?? [:]) }
    }

    private struct Query: Encodable {
        var query: String
        var variables: [String: String] = [:]
    }

    private func graphQL(_ query: String, _ variables: [String: String] = [:]) async throws -> JSONValue {
        let json = try await client.post("", json: Query(query: query, variables: variables))
        if let message = json["errors"].array.first?["message"].string {
            throw message.lowercased().contains("not authorized") ? ProviderError.http(status: 401, message: message)
                : ProviderError.invalidResponse(message)
        }
        return json["data"]
    }

    private static let workspaceFields = """
    id name plan
    customer { usageLimit { hardLimit softLimit } }
    projects(first: 100) { edges { node { id name
      environments { edges { node { id name } } }
      services { edges { node { id name } } } } } }
    """

    private func workspaces() async throws -> [JSONValue] {
        if let workspaceID {
            let data = try await graphQL("query($id: String!) { workspace(workspaceId: $id) { \(Self.workspaceFields) } }", ["id": workspaceID])
            return [data["workspace"]]
        }
        return try await graphQL("query { me { workspaces { \(Self.workspaceFields) } } }")["me"]["workspaces"].array
    }

    private func usage(workspace: String, period: BillingPeriod) async throws -> [JSONValue] {
        let end = min(period.end(calendar: .utc), .now)
        let query = """
        query($w: String!, $s: DateTime!, $e: DateTime!) {
          usage(workspaceId: $w, startDate: $s, endDate: $e, includeDeleted: true,
                measurements: [CPU_USAGE, MEMORY_USAGE_GB, NETWORK_TX_GB, DISK_USAGE_GB, BACKUP_USAGE_GB],
                groupBy: [PROJECT_ID, SERVICE_ID, ENVIRONMENT_ID]) {
            measurement value tags { projectId serviceId environmentId }
          }
        }
        """
        return try await graphQL(query, ["w": workspace, "s": period.start(calendar: .utc).iso8601, "e": end.iso8601])["usage"].array
    }
}

/// Workspaces and usage → a report. Pure, tested against fixtures.
public struct RailwayAttribution: Sendable {
    public let pricing: RailwayPricing
    public let environments: EnvironmentClassifier

    public init(pricing: RailwayPricing = .init(), environments: EnvironmentClassifier = .default) {
        self.pricing = pricing
        self.environments = environments
    }

    /// Price of one unit of a measurement, and how it is shown.
    func price(_ measurement: String) -> (amount: Double, label: String, group: String)? {
        let perMinute = 1 / RailwayPricing.minutesPerMonth
        switch measurement {
        case "CPU_USAGE": return (pricing.vcpuPerMonth * perMinute, "vCPU", "compute")
        case "MEMORY_USAGE_GB": return (pricing.memoryGBPerMonth * perMinute, "Memory", "compute")
        case "NETWORK_TX_GB": return (pricing.egressPerGB, "Egress", "network")
        case "DISK_USAGE_GB": return (pricing.volumeGBPerMonth * perMinute, "Volume", "storage")
        case "BACKUP_USAGE_GB": return (pricing.backupGBPerMonth * perMinute, "Backups", "storage")
        default: return nil
        }
    }

    func planFee(_ plan: String?) -> Double {
        switch plan {
        case "HOBBY": pricing.hobbyPlan
        case "PRO": pricing.proPlan
        default: 0
        }
    }

    public func report(accountID: UUID, period: BillingPeriod, workspaces: [JSONValue], usage: [String: [JSONValue]],
                       generatedAt: Date = .now) -> CostReport {
        var charges: [UsageCharge] = []
        var included = 0.0
        var unlimited: [String] = []
        for ws in workspaces {
            guard let wsID = ws["id"].string else { continue }
            var projects: [String: String] = [:], services: [String: String] = [:], envs: [String: String] = [:]
            for p in ws["projects"]["edges"].array.map({ $0["node"] }) {
                guard let id = p["id"].string else { continue }
                projects[id] = p["name"].string ?? id
                for s in p["services"]["edges"].array.map({ $0["node"] }) { if let sid = s["id"].string { services[sid] = s["name"].string } }
                for e in p["environments"]["edges"].array.map({ $0["node"] }) { if let eid = e["id"].string { envs[eid] = e["name"].string } }
            }
            for row in usage[wsID] ?? [] {
                guard let measurement = row["measurement"].string, let unit = price(measurement),
                      let value = row["value"].double, value > 0 else { continue }
                let tags = row["tags"]
                let projectID = tags["projectId"].string ?? ""
                let service = tags["serviceId"].string.map { services[$0] ?? "Deleted service" } ?? "Project-wide"
                charges.append(UsageCharge(projectID: projectID, projectName: projects[projectID] ?? (projectID.isEmpty ? "No project" : "Deleted project"),
                                           service: service, item: unit.label, group: unit.group, amount: value * unit.amount,
                                           environment: tags["environmentId"].string.flatMap { envs[$0] }))
            }
            let fee = planFee(ws["plan"].string)
            if fee > 0 {
                let name = ws["name"].string ?? "Railway"
                charges.append(UsageCharge(projectID: "", projectName: "\(name) plan", service: "Plan",
                                           item: "\(ws["plan"].string?.capitalized ?? "") plan", group: "other", amount: fee, isFixed: true))
                included += fee
            }
            if ws["customer"]["usageLimit"]["hardLimit"].isNull { unlimited.append(ws["name"].string ?? wsID) }
        }

        let nonProduction = environments.nonProduction
        return UsageReportBuilder.report(
            accountID: accountID, period: period, currency: "USD", charges: charges, includedUsage: included, isEstimate: true,
            environments: environments, generatedAt: generatedAt,
            findings: { views in
                var out: [Finding] = []
                if let env = views.first(where: { $0.id == CostView.environment }) {
                    let nodes = env.root.children.filter { nonProduction.contains(String($0.id.dropFirst("env/".count))) }
                    let total = nodes.reduce(0) { $0 + $1.cost }
                    if total > 0 {
                        out.append(Finding(kind: .review, title: "Non-production environments",
                                           note: "Railway bills idle services by the minute. App sleeping (serverless) or deleting PR environments once merged stops it.",
                                           amount: total, viewID: CostView.environment, nodeIDs: nodes.map(\.id)))
                    }
                }
                if !unlimited.isEmpty {
                    out.append(Finding(kind: .info, title: "No hard usage limit",
                                       note: "\(unlimited.joined(separator: ", ")): nothing stops a runaway service. Set one under Workspace → Usage.",
                                       amount: 0))
                }
                return out
            },
            warnings: ["Estimated from usage and the prices in Settings → Pricing. Railway invoices by billing cycle, not calendar month."])
    }
}
