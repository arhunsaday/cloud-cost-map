import CloudCostCore
import Foundation
import Observation

enum ChartStyle: String, CaseIterable, Identifiable {
    case sunburst, treemap, list

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var symbol: String {
        switch self {
        case .sunburst: "chart.pie"
        case .treemap: "square.grid.3x3.square"
        case .list: "list.bullet.indent"
        }
    }
}

/// What the menu bar shows next to its icon.
enum MenuBarValue: String, CaseIterable, Identifiable {
    case monthToDate, forecast, today, yesterday, budget

    var id: String { rawValue }
    var title: String {
        switch self {
        case .monthToDate: "Month to date"
        case .forecast: "Forecast for the month"
        case .today: "Today so far"
        case .yesterday: "Yesterday"
        case .budget: "Share of budget used"
        }
    }
}

/// The symbol before the menu bar value.
enum MenuBarIcon: String, CaseIterable, Identifiable {
    case pie, bars, gauge, cloud, card, banknote, none

    var id: String { rawValue }
    var title: String {
        switch self {
        case .pie: "Pie chart"
        case .bars: "Bar chart"
        case .gauge: "Gauge"
        case .cloud: "Cloud"
        case .card: "Card"
        case .banknote: "Banknote"
        case .none: "None"
        }
    }
    var symbol: String? {
        switch self {
        case .pie: "chart.pie.fill"
        case .bars: "chart.bar.fill"
        case .gauge: "gauge.with.needle"
        case .cloud: "cloud.fill"
        case .card: "creditcard"
        case .banknote: "banknote"
        case .none: nil
        }
    }
}

/// User settings, persisted in UserDefaults as they change.
@MainActor @Observable
final class Preferences {
    private let defaults: UserDefaults

    var monthsToLoad: Int { didSet { defaults.set(monthsToLoad, forKey: "monthsToLoad") } }
    /// Hours between background refreshes; 0 turns it off.
    var refreshIntervalHours: Int { didSet { defaults.set(refreshIntervalHours, forKey: "refreshIntervalHours") } }
    var showsMenuBarExtra: Bool { didSet { defaults.set(showsMenuBarExtra, forKey: "showsMenuBarExtra") } }
    var sunburstRings: Int { didSet { defaults.set(sunburstRings, forKey: "sunburstRings") } }
    var chartStyle: ChartStyle { didSet { defaults.set(chartStyle.rawValue, forKey: "chartStyle") } }
    var viewID: String { didSet { defaults.set(viewID, forKey: "viewID") } }
    var environments: EnvironmentClassifier {
        didSet { defaults.set(try? JSONEncoder().encode(environments), forKey: "environments") }
    }
    /// Every amount is converted to it; budgets are typed in it.
    var displayCurrency: String { didSet { defaults.set(displayCurrency, forKey: "displayCurrency") } }
    /// Days of recent spend the forecast follows; 0 uses the whole month so far.
    var forecastPaceDays: Int { didSet { defaults.set(forecastPaceDays, forKey: "forecastPaceDays") } }
    var menuBarIcon: MenuBarIcon { didSet { defaults.set(menuBarIcon.rawValue, forKey: "menuBarIcon") } }
    var menuBarValue: MenuBarValue { didSet { defaults.set(menuBarValue.rawValue, forKey: "menuBarValue") } }
    /// What the menu bar value covers: "all", "account:<uuid>" or "project:<id>".
    var menuBarScope: String { didSet { defaults.set(menuBarScope, forKey: "menuBarScope") } }
    /// Rows of the menu bar window: side projects instead of accounts.
    var menuBarListsProjects: Bool { didSet { defaults.set(menuBarListsProjects, forKey: "menuBarListsProjects") } }
    var alertsEnabled: Bool { didSet { defaults.set(alertsEnabled, forKey: "alertsEnabled") } }
    var alertRules: AlertRules { didSet { defaults.set(try? JSONEncoder().encode(alertRules), forKey: "alertRules") } }
    var pricing: ProviderPricing { didSet { defaults.set(try? JSONEncoder().encode(pricing), forKey: "pricing") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            "monthsToLoad": 6, "refreshIntervalHours": 6, "showsMenuBarExtra": true, "sunburstRings": 3,
            "chartStyle": ChartStyle.sunburst.rawValue, "viewID": CostView.environment,
            "displayCurrency": Locale.current.currency?.identifier ?? "USD", "forecastPaceDays": 7,
            "menuBarIcon": MenuBarIcon.pie.rawValue, "menuBarValue": MenuBarValue.monthToDate.rawValue, "menuBarScope": "all",
        ])
        monthsToLoad = defaults.integer(forKey: "monthsToLoad")
        refreshIntervalHours = defaults.integer(forKey: "refreshIntervalHours")
        showsMenuBarExtra = defaults.bool(forKey: "showsMenuBarExtra")
        sunburstRings = defaults.integer(forKey: "sunburstRings")
        chartStyle = ChartStyle(rawValue: defaults.string(forKey: "chartStyle") ?? "") ?? .sunburst
        viewID = defaults.string(forKey: "viewID") ?? CostView.environment
        environments = defaults.data(forKey: "environments")
            .flatMap { try? JSONDecoder().decode(EnvironmentClassifier.self, from: $0) } ?? .default
        displayCurrency = defaults.string(forKey: "displayCurrency") ?? "USD"
        forecastPaceDays = defaults.integer(forKey: "forecastPaceDays")
        menuBarIcon = MenuBarIcon(rawValue: defaults.string(forKey: "menuBarIcon") ?? "") ?? .pie
        menuBarValue = MenuBarValue(rawValue: defaults.string(forKey: "menuBarValue") ?? "") ?? .monthToDate
        menuBarScope = defaults.string(forKey: "menuBarScope") ?? "all"
        menuBarListsProjects = defaults.bool(forKey: "menuBarListsProjects")
        alertsEnabled = defaults.bool(forKey: "alertsEnabled")
        alertRules = defaults.data(forKey: "alertRules").flatMap { try? JSONDecoder().decode(AlertRules.self, from: $0) } ?? AlertRules()
        pricing = defaults.data(forKey: "pricing").flatMap { try? JSONDecoder().decode(ProviderPricing.self, from: $0) } ?? .default
    }
}
