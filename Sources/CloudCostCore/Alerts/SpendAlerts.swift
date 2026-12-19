import Foundation

/// When to warn about spend. Edited in Settings → Alerts.
public struct AlertRules: Codable, Sendable, Hashable {
    /// Percentages of a budget whose crossing is worth a notification.
    public var budgetThresholds: [Int] = [80, 100]
    /// Warn once a month when the forecast goes over budget before the spend does.
    public var forecastOverBudget = true
    /// A day costing this many times the median of the days before is a spike; 0 turns it off.
    public var spikeMultiplier = 3.0
    /// Spikes smaller than this, in the display currency, are ignored.
    public var spikeMinimum = 5.0
    /// Days the median is taken over.
    public var spikeLookbackDays = 14

    public init() {}
}

/// Something spend alerts are evaluated for: an account or a side project.
public struct AlertSubject: Sendable {
    /// Stable, e.g. "account:<uuid>" or "project:<id>": part of each alert key.
    public var id: String
    public var name: String
    public var currency: String
    public var billed: Double
    public var forecast: Double?
    public var budget: Double?
    /// Complete days, oldest first, ending with the most recent one.
    public var days: [DayCost]

    public init(id: String, name: String, currency: String, billed: Double, forecast: Double? = nil, budget: Double? = nil,
                days: [DayCost] = []) {
        self.id = id
        self.name = name
        self.currency = currency
        self.billed = billed
        self.forecast = forecast
        self.budget = budget
        self.days = days
    }
}

/// Usage-based cost of one calendar day.
public struct DayCost: Sendable, Hashable {
    /// "2026-12-03".
    public var date: String
    public var amount: Double

    public init(date: String, amount: Double) {
        self.date = date
        self.amount = amount
    }
}

public struct SpendAlert: Sendable, Hashable {
    public enum Kind: String, Sendable { case budget, forecast, spike }

    /// Unique per subject, kind and period or day: sent once.
    public var key: String
    public var kind: Kind
    public var title: String
    public var body: String
}

public enum SpendAlerts {
    /// The alerts `subject` deserves for `period`, the running month. The
    /// caller remembers which keys it has sent.
    public static func evaluate(_ subject: AlertSubject, period: BillingPeriod, rules: AlertRules) -> [SpendAlert] {
        var out: [SpendAlert] = []
        let money = { (amount: Double) in amount.formatted(.currency(code: subject.currency).precision(.fractionLength(0...2))) }

        if let budget = subject.budget, budget > 0 {
            let used = subject.billed / budget * 100
            // Only the highest threshold crossed: a first refresh past 100 % says so once, not twice.
            if let threshold = rules.budgetThresholds.filter({ used >= Double($0) }).max() {
                out.append(SpendAlert(key: "budget:\(subject.id):\(period.code):\(threshold)", kind: .budget,
                                      title: "\(subject.name): \(threshold) % of budget",
                                      body: "\(money(subject.billed)) spent of \(money(budget)) in \(period.title)."))
            }
            if rules.forecastOverBudget, subject.billed < budget, let forecast = subject.forecast, forecast > budget {
                out.append(SpendAlert(key: "forecast:\(subject.id):\(period.code)", kind: .forecast,
                                      title: "\(subject.name) is on track to exceed its budget",
                                      body: "Forecast \(money(forecast)) against \(money(budget)) for \(period.title)."))
            }
        }

        if let spike = spike(in: subject.days, rules: rules) {
            out.append(SpendAlert(key: "spike:\(subject.id):\(spike.day.date)", kind: .spike,
                                  title: "\(subject.name): spend spike",
                                  body: "\(money(spike.day.amount)) on \(spike.day.date), \(spike.multiple) the usual \(money(spike.median)) a day."))
        }
        return out
    }

    /// The last day, when it costs more than `spikeMultiplier` times the median
    /// of the days before it and more than `spikeMinimum`.
    static func spike(in days: [DayCost], rules: AlertRules) -> (day: DayCost, median: Double, multiple: String)? {
        guard rules.spikeMultiplier > 0, let last = days.last, last.amount >= rules.spikeMinimum else { return nil }
        let before = days.dropLast().suffix(rules.spikeLookbackDays).map(\.amount).sorted()
        // A week of history at least, so a new project's first days are not all spikes.
        guard before.count >= 7 else { return nil }
        let median = before.count % 2 == 1 ? before[before.count / 2] : (before[before.count / 2 - 1] + before[before.count / 2]) / 2
        guard last.amount > rules.spikeMultiplier * median else { return nil }
        let multiple = median > 0 ? "\(Int((last.amount / median).rounded()))×" : "against nothing"
        return (last, median, multiple)
    }

    /// Complete days from the daily series of `reports` (any months, any
    /// order), oldest first, with days missing between reported ones counted
    /// as zero. Today, still running, is left out.
    public static func days(_ reports: [CostReport], before now: Date = .now, calendar: Calendar = .current) -> [DayCost] {
        let today = calendar.startOfDay(for: now)
        var amounts: [Date: Double] = [:]
        for report in reports {
            for d in report.daily {
                guard let date = calendar.date(from: DateComponents(year: report.period.year, month: report.period.month, day: d.day)),
                      date < today else { continue }
                amounts[date, default: 0] += d.amount
            }
        }
        guard let first = amounts.keys.min(), let last = amounts.keys.max() else { return [] }
        var out: [DayCost] = []
        var day = first
        let format = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
        while day <= last {
            out.append(DayCost(date: day.formatted(format), amount: amounts[day] ?? 0))
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return out
    }
}
