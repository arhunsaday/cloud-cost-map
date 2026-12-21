import Foundation

/// A side project as the user thinks of it, spread over several providers: a
/// Vercel project, a Railway service, a Supabase database, an OpenAI project…
public struct SideProject: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// Whole words that put a provider project in this one when its name
    /// contains them: `saas` matches `saas-api` and `saas_prod`.
    public var keywords: [String]
    /// Provider projects (`ProjectRollup.Item.key`) and whole accounts (their
    /// id) assigned by hand. A provider project wins over its account, and an
    /// account over keywords, including another project's.
    public var items: [String]
    public var monthlyBudget: Money?

    public init(id: String = UUID().uuidString, name: String, keywords: [String]? = nil, items: [String] = [],
                monthlyBudget: Money? = nil) {
        self.id = id
        self.name = name
        self.keywords = keywords ?? [name.lowercased()]
        self.items = items
        self.monthlyBudget = monthlyBudget
    }

    func matches(_ name: String) -> Bool {
        let tokens = Set(name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        return keywords.contains { k in
            let words = k.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            return !words.isEmpty && words.allSatisfy(tokens.contains)
        }
    }
}

/// Every account's provider projects grouped into side projects, as one tree.
public struct ProjectRollup: Sendable {
    /// One provider project (or a whole account when the provider has none).
    public struct Item: Sendable, Identifiable {
        /// "<account id>/<node id>", what `SideProject.items` stores.
        public var key: String
        public var account: Account
        public var node: CostNode
        /// The side project it landed in; nil when unassigned.
        public var projectID: String?
        /// Whether it is there by hand rather than by keyword.
        public var isAssigned: Bool

        public var id: String { key }
    }

    public static let unassigned = "unassigned"

    public let items: [Item]
    /// Side project → item → the provider's own breakdown.
    public let root: CostNode

    public static func itemKey(account: UUID, nodeID: String) -> String { "\(account.uuidString)/\(nodeID)" }

    /// `reports` must share a currency; amounts are added as they are.
    public init(projects: [SideProject], reports: [(account: Account, report: CostReport)]) {
        var items: [Item] = []
        for (account, report) in reports {
            let nodes: [CostNode]
            if let view = report.views.first(where: { $0.id == CostView.project }) {
                nodes = view.root.children
            } else if let view = report.views.first {
                var whole = view.root
                whole.id = "*"
                whole.name = account.name
                nodes = [whole]
            } else {
                nodes = []
            }
            for node in nodes where node.cost != 0 {
                let key = Self.itemKey(account: account.id, nodeID: node.id)
                let assigned = projects.first { $0.items.contains(key) } ?? projects.first { $0.items.contains(account.id.uuidString) }
                let matched = assigned ?? projects.first { $0.matches(node.name) }
                items.append(Item(key: key, account: account, node: node, projectID: matched?.id, isAssigned: assigned != nil))
            }
        }
        self.items = items

        func itemNode(_ item: Item, prefix: String) -> CostNode {
            var node = item.node.prefixingIDs(with: "\(prefix)/\(item.account.id.uuidString)")
            node.subtitle = item.account.name
            node.colorKey = "provider:\(item.account.provider.rawValue)"
            return node
        }
        var children = projects.map { p in
            CostNode.group(id: "sp/\(p.id)", name: p.name, colorKey: "sideproject:\(p.id)",
                           children: items.filter { $0.projectID == p.id }.map { itemNode($0, prefix: "sp/\(p.id)") })
        }
        let loose = items.filter { $0.projectID == nil }
        if !loose.isEmpty {
            children.append(.group(id: "sp/\(Self.unassigned)", name: "Unassigned", colorKey: "env:unassigned",
                                   children: loose.map { itemNode($0, prefix: "sp/\(Self.unassigned)") }))
        }
        root = .group(id: "sp", name: "All projects", children: children)
    }

    /// Total of a side project, or of unassigned items for `ProjectRollup.unassigned`.
    public func cost(of projectID: String) -> Double {
        root.find("sp/\(projectID)")?.cost ?? 0
    }

    public func items(in projectID: String?) -> [Item] {
        items.filter { $0.projectID == projectID }.sorted { $0.node.cost > $1.node.cost }
    }
}

extension CostNode {
    /// Prefixes this node's id and its descendants', so the same provider
    /// node can appear in a bigger tree without clashing.
    func prefixingIDs(with prefix: String) -> CostNode {
        var node = self
        node.id = "\(prefix)/\(id)"
        node.children = children.map { $0.prefixingIDs(with: prefix) }
        return node
    }
}
