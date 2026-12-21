import Foundation

/// Fly.io through the billing API that `fly billing usage` reads: usage before
/// credits per app and product, for the running month and the 3 before it.
public struct FlyProvider: CloudProvider {
    public let account: Account
    let client: RESTClient

    public init(account: Account, credentials: CredentialStore) throws {
        // Like flyctl, send `fly tokens create` tokens ("FlyV1 fm2_…") without their scheme.
        let token = try credentials.required("token", "Access token", for: account).replacing(/^(FlyV1|Bearer)\s+/, with: "")
        self.account = account
        let organization = account.setting("organization") ?? "personal"
        let slug = organization.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? organization
        // Billing is served by fly.io itself; api.fly.io answers 404 for it.
        client = RESTClient(baseURL: URL(string: "https://fly.io/api/v1/organizations/\(slug)/billing")!,
                            headers: ["Authorization": "Bearer \(token)"])
    }

    public func validate() async throws {
        _ = try await get("")
    }

    public func fetchReports(for periods: [BillingPeriod], progress: @escaping @Sendable (String) -> Void) async throws -> [CostReport] {
        let current = BillingPeriod(containing: .now, calendar: .utc)
        let oldest = current.previous.previous.previous
        var reports: [CostReport] = []
        for period in periods where period >= oldest && period <= current {
            progress("Reading \(period.title)…")
            let apps = try await usage(period, groupBy: "app")
            let services = try await usage(period, groupBy: "service")
            reports.append(FlyAttribution().report(accountID: account.id, period: period, apps: apps["usage"].array,
                                                   services: services["usage"].array))
        }
        return reports
    }

    /// Fly.io answers 202 with Retry-After while it gathers the usage.
    private func usage(_ period: BillingPeriod, groupBy: String) async throws -> JSONValue {
        let last = min(period.end(calendar: .utc).addingTimeInterval(-86_400), Calendar.utc.startOfDay(for: .now))
        let query = [URLQueryItem(name: "group_by", value: groupBy),
                     URLQueryItem(name: "start_date", value: period.start(calendar: .utc).formatted(.iso8601.year().month().day())),
                     URLQueryItem(name: "end_date", value: last.formatted(.iso8601.year().month().day()))]
        for _ in 0..<12 {
            let (data, http) = try await get("usage", query: query)
            guard http.statusCode == 202 else { return try JSONValue.parse(data) }
            let wait = Int(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 5
            try await Task.sleep(for: .seconds(min(max(wait, 1), 30)))
        }
        throw ProviderError.invalidResponse("Fly.io is still gathering this usage. Try again in a minute.")
    }

    /// A 404 without a message is Fly.io saying the token can't read this organization's billing.
    private func get(_ path: String, query: [URLQueryItem] = []) async throws -> (data: Data, http: HTTPURLResponse) {
        do {
            return try await client.response(path, query: query)
        } catch ProviderError.http(status: 404, _) {
            throw ProviderError.http(status: 404, message: "This token can't read the organization's billing. Check the organization slug, or create a token with fly tokens create org.")
        }
    }
}

/// Usage by app and by service → a report. Pure, tested against fixtures.
public struct FlyAttribution: Sendable {
    public init() {}

    /// Product names onto the shared groups.
    static func group(_ product: String) -> String {
        let p = product.lowercased()
        if ["volume", "storage", "snapshot"].contains(where: p.contains) { return "storage" }
        if ["transfer", "bandwidth", "egress", "ipv"].contains(where: p.contains) { return "network" }
        if ["postgres", "redis", "database"].contains(where: p.contains) { return "db" }
        if ["machine", "cpu", "memory", "ram", "gpu"].contains(where: p.contains) { return "compute" }
        return "other"
    }

    public func report(accountID: UUID, period: BillingPeriod, apps: [JSONValue], services: [JSONValue],
                       generatedAt: Date = .now) -> CostReport {
        var charges: [UsageCharge] = []
        func add(_ entry: JSONValue, id: String, name: String, service: String) {
            let products = entry["products"].array
            for product in products {
                guard let cents = product["usage_cents"].double, cents != 0 else { continue }
                let label = product["product"].string ?? service
                charges.append(UsageCharge(projectID: id, projectName: name, service: service, item: label, group: Self.group(label),
                                           amount: cents / 100))
            }
            if products.isEmpty, let cents = entry["usage_cents"].double, cents != 0 {
                charges.append(UsageCharge(projectID: id, projectName: name, service: service, item: service, group: "other", amount: cents / 100))
            }
        }
        for app in apps {
            guard let name = app["app"].string else { continue }
            add(app, id: name, name: name, service: "Apps")
        }
        // Apps are counted above, one by one; Sprites and the rest are not per app.
        for entry in services {
            guard let service = entry["service"].string, service != "apps" else { continue }
            let name = entry["label"].string ?? service.capitalized
            add(entry, id: "service/\(service)", name: name, service: name)
        }
        return UsageReportBuilder.report(accountID: accountID, period: period, currency: "USD", charges: charges,
                                         generatedAt: generatedAt, warnings: ["Usage before credits."])
    }
}
