import Foundation

/// Everything known about one account for one billing period.
public struct CostReport: Codable, Sendable, Identifiable {
    public var accountID: UUID
    public var period: BillingPeriod
    public var currency: String
    public var generatedAt: Date
    /// What the invoice will say: usage minus credits and discounts.
    public var billed: Double
    /// Usage before credits.
    public var gross: Double
    /// Credits and discounts, as a negative amount.
    public var credits: Double
    /// Recurring charges (plans, seats, subscriptions) billed in full whatever
    /// the usage, so the forecast does not extrapolate them.
    public var fixed: Double
    /// Usage the fixed charges already pay for, such as the USD 5 of usage a
    /// Railway Hobby plan includes. Only usage beyond it adds to the bill.
    public var includedUsage: Double
    /// Usage-based cost per day of the month, for providers that report it.
    /// It may cover only part of the month (some APIs return the last days only).
    public var daily: [DailyCost]
    /// Computed from usage and list prices rather than read from the invoice.
    public var isEstimate: Bool
    public var lines: [CostLine]
    /// The same money cut along different dimensions. The first one is the default.
    public var views: [CostView]
    public var findings: [Finding]
    /// Non-fatal problems met while building the report (missing permission…).
    public var warnings: [String]

    public var id: String { "\(accountID.uuidString)/\(period.code)" }

    public init(
        accountID: UUID,
        period: BillingPeriod,
        currency: String,
        generatedAt: Date = .now,
        billed: Double,
        gross: Double,
        credits: Double,
        fixed: Double = 0,
        includedUsage: Double = 0,
        daily: [DailyCost] = [],
        isEstimate: Bool = false,
        lines: [CostLine],
        views: [CostView],
        findings: [Finding] = [],
        warnings: [String] = []
    ) {
        self.accountID = accountID
        self.period = period
        self.currency = currency
        self.generatedAt = generatedAt
        self.billed = billed
        self.gross = gross
        self.credits = credits
        self.fixed = fixed
        self.includedUsage = includedUsage
        self.daily = daily
        self.isEstimate = isEstimate
        self.lines = lines
        self.views = views
        self.findings = findings
        self.warnings = warnings
    }

    public func view(_ id: CostView.ID?) -> CostView? {
        views.first { $0.id == id } ?? views.first
    }

    public var isPartial: Bool { period.isCurrent() }

    /// Projected total for the month, or nil for closed months and for the
    /// first hours of a month, where it is noise.
    ///
    /// Fixed charges are not extrapolated. Usage grows at the pace of the last
    /// `paceDays` complete days when the provider reports daily costs, and at
    /// the month's average pace otherwise (or when `paceDays` is 0).
    public func forecast(now: Date = .now, paceDays: Int = 0, calendar: Calendar = .current) -> Double? {
        let elapsed = period.elapsedFraction(now, calendar: calendar)
        guard elapsed < 1, elapsed > 0.03 else { return nil }
        let days = Double(period.dayCount(calendar: calendar))
        let usage = max(gross - fixed, 0)
        let today = calendar.component(.day, from: now)
        let complete = daily.filter { $0.day < today }
        let rate: Double
        if paceDays > 0, !complete.isEmpty {
            // Days without usage are left out of provider feeds: they count as zero.
            let window = min(paceDays, today - 1)
            rate = complete.filter { $0.day >= today - window }.reduce(0) { $0 + $1.amount } / Double(window)
        } else {
            rate = usage / (elapsed * days)
        }
        let remaining = rate * days * (1 - elapsed)
        if includedUsage > 0 {
            return billed + max(0, usage + remaining - includedUsage) - max(0, usage - includedUsage)
        }
        // Credits that shrink usage so far (discounts, Savings Plans) are assumed to keep doing so.
        let net = usage > 0 ? max(billed - fixed, 0) / usage : 1
        return billed + remaining * net
    }

    /// Usage-based cost of one day, if the provider reported it.
    public func cost(onDay day: Int) -> Double? {
        daily.first { $0.day == day }?.amount
    }

    /// The same report with every amount multiplied by `rate` and labelled `currency`.
    public func converted(to currency: String, rate: Double) -> CostReport {
        guard currency != self.currency || rate != 1 else { return self }
        var r = self
        r.currency = currency
        r.billed *= rate
        r.gross *= rate
        r.credits *= rate
        r.fixed *= rate
        r.includedUsage *= rate
        r.daily = daily.map { DailyCost(day: $0.day, amount: $0.amount * rate) }
        r.lines = lines.map { var l = $0; l.amount *= rate; return l }
        r.views = views.map { var v = $0; v.root = v.root.scaled(by: rate); return v }
        r.findings = findings.map { var f = $0; f.amount *= rate; return f }
        return r
    }
}

/// Usage-based cost of one day of a billing period.
public struct DailyCost: Codable, Sendable, Hashable {
    /// Day of the month, 1-based.
    public var day: Int
    public var amount: Double

    public init(day: Int, amount: Double) {
        self.day = day
        self.amount = amount
    }
}

/// An amount in a currency, for values the user types (budgets).
public struct Money: Codable, Sendable, Hashable {
    public var amount: Double
    public var currency: String

    public init(_ amount: Double, _ currency: String) {
        self.amount = amount
        self.currency = currency
    }
}

/// One invoice line as the provider reported it.
public struct CostLine: Codable, Sendable, Hashable, Identifiable {
    public var id: String { "\(sku)|\(resource)|\(project ?? "")" }
    public var category: String
    public var product: String
    public var resource: String
    public var sku: String
    public var amount: Double
    public var project: String?
    public var region: String?
    public var quantity: String?

    public init(category: String, product: String, resource: String, sku: String, amount: Double,
                project: String? = nil, region: String? = nil, quantity: String? = nil) {
        self.category = category
        self.product = product
        self.resource = resource
        self.sku = sku
        self.amount = amount
        self.project = project
        self.region = region
        self.quantity = quantity
    }
}

/// A hierarchy of the report's costs along one dimension.
public struct CostView: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    /// SF Symbol name, so the UI does not need to know about every dimension.
    public var symbol: String
    public var root: CostNode

    public init(id: String, title: String, symbol: String, root: CostNode) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.root = root
    }

    public static let environment = "environment"
    public static let service = "service"
    public static let project = "project"
    public static let region = "region"
    /// AWS linked accounts.
    public static let account = "account"
}

/// Something in the bill worth acting on.
public struct Finding: Codable, Sendable, Identifiable, Hashable {
    public enum Kind: String, Codable, Sendable {
        /// Money spent on something nobody uses.
        case reclaim
        /// Probably justified, but worth a decision.
        case review
        case info

        public var symbol: String {
            switch self {
            case .reclaim: "trash.circle.fill"
            case .review: "exclamationmark.circle.fill"
            case .info: "info.circle.fill"
            }
        }
    }

    public var id: String { title }
    public var kind: Kind
    public var title: String
    public var note: String
    public var amount: Double
    /// Nodes of `viewID` this finding is about, for highlighting.
    public var viewID: String?
    public var nodeIDs: [String]

    public init(kind: Kind, title: String, note: String, amount: Double, viewID: String? = nil, nodeIDs: [String] = []) {
        self.kind = kind
        self.title = title
        self.note = note
        self.amount = amount
        self.viewID = viewID
        self.nodeIDs = nodeIDs
    }
}
