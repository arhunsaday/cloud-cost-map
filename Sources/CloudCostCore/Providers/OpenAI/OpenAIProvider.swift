import Foundation

/// OpenAI through the organization Costs API (`/v1/organization/costs`), which
/// needs an Admin key. Costs come in daily buckets, per project and line item.
public struct OpenAIProvider: CloudProvider {
    public let account: Account
    let client: RESTClient
    let options: FetchOptions

    public init(account: Account, credentials: CredentialStore, options: FetchOptions) throws {
        let key = try credentials.required("admin_key", "Admin key", for: account)
        self.account = account
        self.options = options
        client = RESTClient(baseURL: URL(string: "https://api.openai.com/v1")!, headers: ["Authorization": "Bearer \(key)"])
    }

    public func validate() async throws {
        let start = Int(Date.now.addingTimeInterval(-86_400).timeIntervalSince1970)
        _ = try await client.json("organization/costs", query: [.init(name: "start_time", value: "\(start)"), .init(name: "limit", value: "1")])
    }

    public func fetchReports(for periods: [BillingPeriod], progress: @escaping @Sendable (String) -> Void) async throws -> [CostReport] {
        guard let first = periods.min(), let last = periods.max() else { return [] }
        progress("Reading projects…")
        var warnings: [String] = []
        let projects: [String: String]
        do {
            projects = try await projectNames()
        } catch {
            projects = [:]
            warnings.append("Project names could not be read (\(error.localizedDescription)); projects show by id.")
        }

        progress("Reading costs…")
        let start = Int(first.start(calendar: .utc).timeIntervalSince1970)
        let end = Int(min(last.end(calendar: .utc), .now).timeIntervalSince1970)
        var pages: [JSONValue] = []
        var cursor: String?
        repeat {
            var query: [URLQueryItem] = [
                .init(name: "start_time", value: "\(start)"), .init(name: "end_time", value: "\(end)"),
                .init(name: "bucket_width", value: "1d"), .init(name: "limit", value: "180"),
                .init(name: "group_by", value: "project_id"), .init(name: "group_by", value: "line_item"),
            ]
            if let cursor { query.append(.init(name: "page", value: cursor)) }
            let page = try await client.json("organization/costs", query: query)
            pages.append(page)
            cursor = page["has_more"].bool == true ? page["next_page"].string : nil
        } while cursor != nil && pages.count < 50

        let attribution = OpenAIAttribution(projects: projects, environments: options.environments)
        return attribution.reports(accountID: account.id, periods: periods, pages: pages, warnings: warnings)
    }

    private func projectNames() async throws -> [String: String] {
        var names: [String: String] = [:]
        var after: String?
        for _ in 0..<20 {
            var query: [URLQueryItem] = [.init(name: "limit", value: "100"), .init(name: "include_archived", value: "true")]
            if let after { query.append(.init(name: "after", value: after)) }
            let page = try await client.json("organization/projects", query: query)
            for p in page["data"].array {
                if let id = p["id"].string { names[id] = p["name"].string ?? id }
            }
            guard page["has_more"].bool == true, let last = page["last_id"].string else { break }
            after = last
        }
        return names
    }
}

/// Costs API pages → reports. Pure, tested against fixtures.
public struct OpenAIAttribution: Sendable {
    public let projects: [String: String]
    public let environments: EnvironmentClassifier

    public init(projects: [String: String], environments: EnvironmentClassifier = .default) {
        self.projects = projects
        self.environments = environments
    }

    public func reports(accountID: UUID, periods: [BillingPeriod], pages: [JSONValue], warnings: [String] = [],
                        generatedAt: Date = .now) -> [CostReport] {
        let byPeriod = charges(pages)
        let currency = pages.lazy.flatMap { $0["data"].array }.flatMap { $0["results"].array }
            .compactMap { $0["amount"]["currency"].string?.uppercased() }.first ?? "USD"
        return periods.map { period in
            UsageReportBuilder.report(accountID: accountID, period: period, currency: currency, charges: byPeriod[period] ?? [],
                                      environments: environments, generatedAt: generatedAt, warnings: warnings)
        }
    }

    func charges(_ pages: [JSONValue]) -> [BillingPeriod: [UsageCharge]] {
        var out: [BillingPeriod: [UsageCharge]] = [:]
        for bucket in pages.flatMap({ $0["data"].array }) {
            guard let start = bucket["start_time"].double else { continue }
            let date = Date(timeIntervalSince1970: start)
            let period = BillingPeriod(containing: date, calendar: .utc)
            let day = Calendar.utc.component(.day, from: date)
            for result in bucket["results"].array {
                guard let amount = result["amount"]["value"].double, amount != 0 else { continue }
                let projectID = result["project_id"].string ?? ""
                let lineItem = result["line_item"].string ?? "Unspecified"
                out[period, default: []].append(UsageCharge(
                    projectID: projectID,
                    projectName: projectID.isEmpty ? "No project" : projects[projectID] ?? projectID,
                    service: Self.model(of: lineItem), item: lineItem, group: "ai", amount: amount, day: day))
            }
        }
        return out
    }

    /// "gpt-4o-mini-2024-07-18, cached input" → "gpt-4o-mini-2024-07-18".
    static func model(of lineItem: String) -> String {
        lineItem.components(separatedBy: ", ").first ?? lineItem
    }
}
