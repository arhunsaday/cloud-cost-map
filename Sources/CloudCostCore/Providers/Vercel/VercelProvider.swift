import Foundation

/// Vercel through the billing charges API (`/v1/billing/charges`), FOCUS 1.3
/// rows as JSON lines: one per day, product, region and project.
public struct VercelProvider: CloudProvider {
    public let account: Account
    let client: RESTClient
    let teamID: String?
    let options: FetchOptions

    public init(account: Account, credentials: CredentialStore, options: FetchOptions) throws {
        let token = try credentials.required("token", "access token", for: account)
        self.account = account
        self.options = options
        teamID = account.setting("team_id")
        client = RESTClient(baseURL: URL(string: "https://api.vercel.com")!, headers: ["Authorization": "Bearer \(token)"])
    }

    public func validate() async throws {
        _ = try await charges(from: .now.addingTimeInterval(-86_400), to: .now)
    }

    public func fetchReports(for periods: [BillingPeriod], progress: @escaping @Sendable (String) -> Void) async throws -> [CostReport] {
        guard let first = periods.min(), let last = periods.max() else { return [] }
        progress("Reading charges…")
        let rows = try await charges(from: first.start(calendar: .utc), to: min(last.end(calendar: .utc), .now))
        return VercelAttribution(environments: options.environments).reports(accountID: account.id, periods: periods, rows: rows)
    }

    private func charges(from: Date, to: Date) async throws -> [JSONValue] {
        var query: [URLQueryItem] = [.init(name: "from", value: from.iso8601), .init(name: "to", value: to.iso8601)]
        if let teamID { query.append(.init(name: "teamId", value: teamID)) }
        return try VercelAttribution.parseLines(try await client.data("v1/billing/charges", query: query))
    }
}

/// FOCUS rows → reports. Pure, tested against fixtures.
public struct VercelAttribution: Sendable {
    public let environments: EnvironmentClassifier

    public init(environments: EnvironmentClassifier = .default) {
        self.environments = environments
    }

    /// JSON lines; blank lines skipped.
    public static func parseLines(_ data: Data) throws -> [JSONValue] {
        try String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
            .filter { !$0.allSatisfy(\.isWhitespace) }
            .map { try JSONValue.parse(Data($0.utf8)) }
    }

    public func reports(accountID: UUID, periods: [BillingPeriod], rows: [JSONValue], generatedAt: Date = .now) -> [CostReport] {
        let currency = rows.lazy.compactMap { $0["BillingCurrency"].string }.first ?? "USD"
        let byPeriod = Dictionary(grouping: rows.compactMap(Self.charge), by: \.period)
        return periods.map { period in
            UsageReportBuilder.report(accountID: accountID, period: period, currency: currency,
                                      charges: byPeriod[period]?.map(\.charge) ?? [], environments: environments, generatedAt: generatedAt)
        }
    }

    static func charge(_ row: JSONValue) -> (period: BillingPeriod, charge: UsageCharge)? {
        guard let start = row["ChargePeriodStart"].string, let date = FOCUSDate(start), var amount = row["BilledCost"].double,
              amount != 0 else { return nil }
        let category = row["ChargeCategory"].string ?? "Usage"
        if category == "Credit" { amount = -abs(amount) }
        let tags = Self.tags(row["Tags"])
        let projectID = tags["ProjectId"] ?? tags["projectId"] ?? ""
        let service = row["ServiceName"].string ?? row["ChargeDescription"].string ?? "Vercel"
        let product = category == "Tax" ? "Tax" : row["x_ServiceCategory"].string ?? service
        return (date.period, UsageCharge(
            projectID: projectID,
            projectName: tags["ProjectName"] ?? tags["projectName"] ?? (projectID.isEmpty ? "Team-wide" : projectID),
            service: product, item: service,
            group: category == "Tax" ? "other" : UsageReportBuilder.group(focusCategory: row["ServiceCategory"].string),
            amount: amount, day: date.day, isFixed: category == "Purchase",
            region: row["RegionName"].string.flatMap { $0.isEmpty || $0 == "null" ? nil : $0 }))
    }

    /// `Tags` is an object of strings, sometimes sent as a JSON string.
    static func tags(_ value: JSONValue) -> [String: String] {
        var value = value
        if let text = value.string, let parsed = try? JSONValue.parse(Data(text.utf8)) { value = parsed }
        guard case .object(let object) = value else { return [:] }
        return object.compactMapValues(\.string)
    }
}

/// The calendar date of a FOCUS timestamp ("2026-12-03T08:00:00.000Z"). Vercel
/// and Cloudflare days start at local midnight, so the date part is the day.
struct FOCUSDate {
    var period: BillingPeriod
    var day: Int

    init?(_ text: String) {
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        period = BillingPeriod(year: parts[0], month: parts[1])
        day = parts[2]
    }
}
