import CloudCostCore
import Foundation

/// What the menu bar shows, worked out from the preferences.
extension AppModel {
    enum Scope {
        case all
        case account(Account)
        case project(SideProject)

        var name: String {
            switch self {
            case .all: "All accounts"
            case .account(let a): a.name
            case .project(let p): p.name
            }
        }
    }

    var menuBarScope: Scope {
        let value = preferences.menuBarScope
        if value.hasPrefix("account:"), let id = UUID(uuidString: String(value.dropFirst("account:".count))), let a = account(id) {
            return .account(a)
        }
        if value.hasPrefix("project:"), let p = projects.first(where: { "project:\($0.id)" == value }) { return .project(p) }
        return .all
    }

    /// The menu bar text for `value` over `scope`, or nil when there is nothing to show.
    func menuBarText(_ value: MenuBarValue, scope: Scope, now: Date = .now) -> String? {
        let current = BillingPeriod.current(now)
        if case .project(let project) = scope {
            let rollup = rollup(current)
            let billed = rollup.cost(of: project.id)
            switch value {
            case .monthToDate: return billed.money(displayCurrency, compact: true)
            case .forecast: return (forecast(of: project.id, in: rollup) ?? billed).money(displayCurrency, compact: true)
            case .budget: return budget(project).map { (billed / $0).percent }
            case .today, .yesterday: return nil
            }
        }
        let scoped: [Account] = if case .account(let a) = scope { [a] } else { accounts.filter { $0.isEnabled && $0.countsInTotals } }
        let reports = scoped.compactMap { a in report(a.id, current).flatMap { $0.currency == displayCurrency ? (a, $0) : nil } }
        guard !reports.isEmpty else { return nil }
        switch value {
        case .monthToDate:
            return reports.reduce(0) { $0 + $1.1.billed }.money(displayCurrency, compact: true)
        case .forecast:
            return reports.reduce(0) { $0 + (forecast($1.1) ?? $1.1.billed) }.money(displayCurrency, compact: true)
        case .today, .yesterday:
            let day = value == .today ? now : Calendar.current.date(byAdding: .day, value: -1, to: now)!
            let period = BillingPeriod.current(day)
            let dayOfMonth = Calendar.current.component(.day, from: day)
            let amounts = scoped.compactMap { report($0.id, period)?.cost(onDay: dayOfMonth) }
            return amounts.isEmpty ? nil : amounts.reduce(0, +).money(displayCurrency, compact: true)
        case .budget:
            let budgeted = reports.compactMap { a, r in budget(a).map { (r.billed, $0) } }
            let total = budgeted.reduce(0) { $0 + $1.1 }
            return total > 0 ? (budgeted.reduce(0) { $0 + $1.0 } / total).percent : nil
        }
    }
}
