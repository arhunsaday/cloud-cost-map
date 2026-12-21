import Foundation

/// One priced line of a usage-based bill, as the platform providers (OpenAI,
/// Vercel, Railway…) report it once parsed.
public struct UsageCharge: Sendable, Hashable {
    /// Provider identifier of the project the charge belongs to; empty when none.
    public var projectID: String
    public var projectName: String
    public var service: String
    /// The finest label: a model and token type, a SKU, a resource.
    public var item: String
    /// One of `UsageReportBuilder.groups`, which also picks the colour.
    public var group: String
    /// Negative for credits.
    public var amount: Double
    /// Day of the month for usage-based charges; nil for monthly totals.
    public var day: Int?
    /// A plan or subscription billed whatever the usage.
    public var isFixed: Bool
    public var environment: String?
    public var region: String?

    public init(projectID: String, projectName: String, service: String, item: String, group: String, amount: Double,
                day: Int? = nil, isFixed: Bool = false, environment: String? = nil, region: String? = nil) {
        self.projectID = projectID
        self.projectName = projectName
        self.service = service
        self.item = item
        self.group = group
        self.amount = amount
        self.day = day
        self.isFixed = isFixed
        self.environment = environment
        self.region = region
    }
}

/// Turns `UsageCharge`s into a `CostReport` whose first view is by project, so
/// every platform provider gets the same charts, daily series and project
/// rollup without its own tree code.
public enum UsageReportBuilder {
    public static let groups: [(key: String, label: String)] = [
        ("compute", "Compute"), ("db", "Databases"), ("network", "Network"), ("storage", "Storage"),
        ("ai", "AI"), ("other", "Other Services"),
    ]

    public static func groupLabel(_ key: String) -> String {
        groups.first { $0.key == key }?.label ?? key
    }

    /// Node id of a provider project in the project view.
    public static func projectNodeID(_ projectID: String) -> String {
        "proj/\(projectID.isEmpty ? "none" : projectID)"
    }

    /// FOCUS `ServiceCategory` values onto the shared groups.
    public static func group(focusCategory: String?) -> String {
        switch focusCategory?.lowercased() ?? "" {
        case "compute": "compute"
        case "databases": "db"
        case "networking": "network"
        case "storage": "storage"
        case "ai and machine learning": "ai"
        default: "other"
        }
    }

    public static func report(accountID: UUID, period: BillingPeriod, currency: String, charges: [UsageCharge],
                              includedUsage: Double = 0, isEstimate: Bool = false,
                              environments: EnvironmentClassifier = .default, generatedAt: Date = .now,
                              findings: ([CostView]) -> [Finding] = { _ in [] }, warnings: [String] = []) -> CostReport {
        let costs = charges.filter { $0.amount > 0 }
        let gross = costs.reduce(0) { $0 + $1.amount }
        let fixed = costs.filter(\.isFixed).reduce(0) { $0 + $1.amount }
        let usage = gross - fixed
        let credits = charges.filter { $0.amount < 0 }.reduce(0) { $0 + $1.amount } - min(usage, includedUsage)

        var perDay: [Int: Double] = [:]
        for c in costs where !c.isFixed { if let day = c.day { perDay[day, default: 0] += c.amount } }
        let daily = perDay.keys.sorted().map { DailyCost(day: $0, amount: perDay[$0]!) }

        struct LineKey: Hashable { var project, service, item, group: String; var region: String? }
        let lines = Dictionary(grouping: costs, by: { LineKey(project: $0.projectName, service: $0.service, item: $0.item, group: $0.group, region: $0.region) })
            .map { key, items in
                CostLine(category: groupLabel(key.group), product: key.service, resource: key.item, sku: "\(key.service)/\(key.item)",
                         amount: items.reduce(0) { $0 + $1.amount }, project: key.project, region: key.region)
            }
            .sorted { $0.amount > $1.amount }

        let projectView = CostView(id: CostView.project, title: "Project", symbol: "folder",
                                   root: .group(id: "proj", name: "All projects", children: projectNodes(costs)))
        var views = [projectView, serviceView(costs)]
        if costs.contains(where: { $0.environment != nil }) {
            views.append(environmentView(costs, environments: environments))
        }
        if Set(costs.compactMap(\.region)).count > 1 {
            views.append(regionView(costs))
        }

        return CostReport(accountID: accountID, period: period, currency: currency, generatedAt: generatedAt,
                          billed: gross + credits, gross: gross, credits: credits, fixed: fixed, includedUsage: includedUsage,
                          daily: daily, isEstimate: isEstimate, lines: lines, views: views,
                          findings: findings(views).sorted { $0.amount > $1.amount }, warnings: warnings)
    }

    // MARK: - Views

    /// project → service → item.
    private static func projectNodes(_ costs: [UsageCharge]) -> [CostNode] {
        Dictionary(grouping: costs, by: \.projectID).map { projectID, items in
            let id = projectNodeID(projectID)
            return .group(id: id, name: items[0].projectName, colorKey: "project:\(projectID)",
                          children: serviceNodes(items, prefix: id))
        }
    }

    /// service → item, collapsed to one leaf when a service has a single item.
    private static func serviceNodes(_ costs: [UsageCharge], prefix: String) -> [CostNode] {
        Dictionary(grouping: costs, by: \.service).map { service, items in
            let id = "\(prefix)/\(service)"
            let group = items[0].group
            let leaves = Dictionary(grouping: items, by: \.item).map { item, entries in
                CostNode(id: "\(id)/\(item)", name: item, subtitle: service, cost: entries.reduce(0) { $0 + $1.amount },
                         detail: "\(service): \(item)", skus: ["\(service)/\(item)"], colorKey: group)
            }
            if leaves.count == 1 {
                var only = leaves[0]
                only.id = id
                only.name = service
                only.subtitle = leaves[0].name == service ? nil : leaves[0].name
                return only
            }
            return .group(id: id, name: service, colorKey: group, children: leaves)
        }
    }

    /// group → service → project.
    private static func serviceView(_ costs: [UsageCharge]) -> CostView {
        let nodes: [CostNode] = groups.compactMap { g in
            let items = costs.filter { $0.group == g.key }
            guard !items.isEmpty else { return nil }
            let services = Dictionary(grouping: items, by: \.service).map { service, entries in
                CostNode.group(id: "svc/\(g.key)/\(service)", name: service, colorKey: g.key,
                               children: Dictionary(grouping: entries, by: \.projectID).map { projectID, e in
                                   CostNode(id: "svc/\(g.key)/\(service)/\(projectID)", name: e[0].projectName, subtitle: service,
                                            cost: e.reduce(0) { $0 + $1.amount }, detail: "\(service) in \(e[0].projectName)",
                                            colorKey: g.key)
                               })
            }
            return .group(id: "svc/\(g.key)", name: g.label, colorKey: g.key, children: services)
        }
        return CostView(id: CostView.service, title: "Service", symbol: "square.grid.2x2",
                        root: .group(id: "svc", name: "All services", children: nodes))
    }

    /// environment → project → service.
    private static func environmentView(_ costs: [UsageCharge], environments: EnvironmentClassifier) -> CostView {
        let byEnv = Dictionary(grouping: costs) { c in
            c.environment.flatMap { environments.classify($0) } ?? EnvironmentClassifier.shared
        }
        let nodes: [CostNode] = environments.order.compactMap { env in
            guard let items = byEnv[env] else { return nil }
            let projects = Dictionary(grouping: items, by: \.projectID).map { projectID, e in
                CostNode.group(id: "env/\(env)/\(projectID)", name: e[0].projectName, colorKey: "project:\(projectID)",
                               children: serviceNodes(e, prefix: "env/\(env)/\(projectID)"))
            }
            return .group(id: "env/\(env)", name: environments.name(of: env), colorKey: "env:\(env)", children: projects)
        }
        var root = CostNode.group(id: "env", name: "All environments", children: nodes)
        root.children = nodes
        return CostView(id: CostView.environment, title: "Environment", symbol: "square.stack.3d.up", root: root)
    }

    /// region → service.
    private static func regionView(_ costs: [UsageCharge]) -> CostView {
        let nodes = Dictionary(grouping: costs, by: { $0.region ?? "Global" }).map { region, items in
            CostNode.group(id: "rgn/\(region)", name: region, colorKey: "region:\(region)",
                           children: serviceNodes(items, prefix: "rgn/\(region)"))
        }
        return CostView(id: CostView.region, title: "Region", symbol: "globe", root: .group(id: "rgn", name: "All regions", children: nodes))
    }
}
