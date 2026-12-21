import Foundation

/// Supabase through the Management API, which has no billing endpoint: the
/// running month is estimated from each organization's plan and each active
/// project's add-ons (compute, PITR, IPv4…). Usage beyond plan quotas (egress,
/// storage, monthly active users) is not included.
public struct SupabaseProvider: CloudProvider {
    public let account: Account
    let client: RESTClient
    let organization: String?
    let options: FetchOptions

    public init(account: Account, credentials: CredentialStore, options: FetchOptions) throws {
        let token = try credentials.required("token", "access token", for: account)
        self.account = account
        self.options = options
        organization = account.setting("organization")
        client = RESTClient(baseURL: URL(string: "https://api.supabase.com/v1")!, headers: ["Authorization": "Bearer \(token)"])
    }

    public func validate() async throws {
        _ = try await client.json("organizations")
    }

    public func fetchReports(for periods: [BillingPeriod], progress: @escaping @Sendable (String) -> Void) async throws -> [CostReport] {
        let current = BillingPeriod.current()
        guard periods.contains(current) else { return [] }
        progress("Reading organizations…")
        let client = client
        let slugs = try await client.json("organizations").array.compactMap { $0["slug"].string ?? $0["id"].string }
            .filter { organization == nil || $0 == organization }
        let orgs = try await withThrowingTaskGroup(of: JSONValue.self) { group in
            for slug in slugs { group.addTask { try await client.json("organizations/\(slug)") } }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        progress("Reading projects…")
        let projects = try await client.json("projects").array.filter { p in
            slugs.contains(p["organization_slug"].string ?? p["organization_id"].string ?? "")
        }
        let addons = try await withThrowingTaskGroup(of: (String, JSONValue).self) { group in
            for p in projects where SupabaseAttribution.isRunning(p) {
                guard let ref = p["ref"].string ?? p["id"].string else { continue }
                group.addTask { (ref, try await client.json("projects/\(ref)/billing/addons")) }
            }
            return try await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
        return [SupabaseAttribution(pricing: options.pricing.supabase, environments: options.environments)
            .report(accountID: account.id, period: current, organizations: orgs, projects: projects, addons: addons)]
    }
}

/// Organizations, projects and add-ons → an estimated report. Pure, tested against fixtures.
public struct SupabaseAttribution: Sendable {
    public let pricing: SupabasePricing
    public let environments: EnvironmentClassifier

    public init(pricing: SupabasePricing = .init(), environments: EnvironmentClassifier = .default) {
        self.pricing = pricing
        self.environments = environments
    }

    /// Statuses in which compute is billed; paused and removed projects cost nothing.
    static func isRunning(_ project: JSONValue) -> Bool {
        ["ACTIVE_HEALTHY", "ACTIVE_UNHEALTHY", "COMING_UP", "RESTARTING", "UPGRADING", "RESTORING"].contains(project["status"].string ?? "")
    }

    func planFee(_ plan: String?) -> Double {
        switch plan {
        case "pro": pricing.proPlan
        case "team": pricing.teamPlan
        default: 0
        }
    }

    public func report(accountID: UUID, period: BillingPeriod, organizations: [JSONValue], projects: [JSONValue],
                       addons: [String: JSONValue], now: Date = .now, generatedAt: Date = .now) -> CostReport {
        var charges: [UsageCharge] = []
        var included = 0.0
        var plans: [String: String] = [:]
        for org in organizations {
            let plan = org["plan"].string ?? "free"
            if let id = org["id"].string { plans[id] = plan }
            let fee = planFee(plan)
            guard fee > 0 else { continue }
            let name = org["name"].string ?? "Supabase"
            charges.append(UsageCharge(projectID: "", projectName: "\(name) plan", service: "Plan", item: "\(plan.capitalized) plan",
                                       group: "other", amount: fee, isFixed: true))
            included += pricing.computeCredit
        }

        let start = period.start(calendar: .utc)
        let end = min(now, period.end(calendar: .utc))
        let iso = Date.ISO8601FormatStyle()
        for project in projects where Self.isRunning(project) {
            guard let ref = project["ref"].string ?? project["id"].string else { continue }
            let name = project["name"].string ?? ref
            let plan = plans[project["organization_slug"].string ?? ""] ?? plans[project["organization_id"].string ?? ""] ?? "free"
            let created = project["created_at"].string.flatMap { try? iso.parse($0) } ?? start
            let hours = max(0, end.timeIntervalSince(max(start, created)) / 3600)
            var selected = addons[ref]?["selected_addons"].array ?? []
            if plan != "free", !selected.contains(where: { $0["type"].string == "compute_instance" }) {
                selected.append(.object(["type": .string("compute_instance"), "variant": .object([
                    "name": .string("Micro"),
                    "price": .object(["interval": .string("hourly"), "amount": .number(pricing.microComputeHourly)]),
                ])]))
            }
            for addon in selected {
                let price = addon["variant"]["price"]
                guard let amount = price["amount"].double, amount > 0 else { continue }
                let hourly = price["interval"].string == "hourly"
                let type = addon["type"].string ?? "addon"
                charges.append(UsageCharge(projectID: ref, projectName: name, service: Self.label(type),
                                           item: addon["variant"]["name"].string ?? type, group: type == "compute_instance" ? "db" : "other",
                                           amount: hourly ? amount * hours : amount, isFixed: !hourly,
                                           environment: name, region: project["region"].string))
            }
        }

        let nonProduction = environments.nonProduction
        return UsageReportBuilder.report(
            accountID: accountID, period: period, currency: "USD", charges: charges, includedUsage: included, isEstimate: true,
            environments: environments, generatedAt: generatedAt,
            findings: { views in
                guard let env = views.first(where: { $0.id == CostView.environment }) else { return [] }
                let compute = env.root.children.filter { nonProduction.contains(String($0.id.dropFirst("env/".count))) }
                    .flatMap(\.leaves).filter { $0.colorKey == "db" }
                let total = compute.reduce(0) { $0 + $1.cost }
                guard total > 0 else { return [] }
                return [Finding(kind: .review, title: "Compute outside production",
                                note: "Development and staging projects can usually run on Micro, or be paused when nobody works on them.",
                                amount: total, viewID: CostView.environment, nodeIDs: compute.map(\.id))]
            },
            warnings: ["Estimated from plans and add-ons. Usage beyond plan quotas (egress, storage, monthly active users) is not included; the Usage page in the dashboard has it."])
    }

    static func label(_ type: String) -> String {
        switch type {
        case "compute_instance": "Compute"
        case "pitr": "Point-in-time recovery"
        case "ipv4": "IPv4 address"
        case "custom_domain": "Custom domain"
        case "log_drain": "Log drain"
        default: type.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }
}
