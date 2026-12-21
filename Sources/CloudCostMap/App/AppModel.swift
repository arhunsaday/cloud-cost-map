import CloudCostCore
import Foundation
import Observation

enum SidebarItem: Hashable {
    case overview
    case projects
    case account(UUID)
}

enum FetchStatus: Equatable {
    case idle
    case loading(String)
    case failed(String)

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}

/// App-wide state: accounts, their reports and fetching. Views read from it;
/// only it talks to providers, the Keychain and the disk.
@MainActor @Observable
final class AppModel {
    let preferences: Preferences
    let credentials = KeychainStore()
    private let storage: Storage
    private let notifier = Notifier()

    private(set) var accounts: [Account]
    /// Reports per account and period, as fetched.
    private var fetched: [UUID: [BillingPeriod: CostReport]] = [:]
    /// The same reports in the display currency, when an exchange rate is known.
    private(set) var reports: [UUID: [BillingPeriod: CostReport]] = [:]
    private(set) var status: [UUID: FetchStatus] = [:]
    private(set) var projects: [SideProject]
    private(set) var rates: ExchangeRates?

    var selection: SidebarItem? = .overview
    var period: BillingPeriod = .current()
    var isAddingAccount = false
    var editingAccount: Account?

    private var autoRefreshTask: Task<Void, Never>?

    init(preferences: Preferences, storage: Storage = .shared) {
        self.preferences = preferences
        self.storage = storage
        accounts = storage.loadAccounts()
        projects = storage.loadProjects()
        rates = storage.loadRates()
        for account in accounts {
            let cached = storage.loadReports(account.id)
            fetched[account.id] = Dictionary(cached.map { ($0.period, $0) }, uniquingKeysWith: { a, _ in a })
        }
        reconvert()
        if let first = accounts.first, accounts.count == 1 { selection = .account(first.id) }
    }

    // MARK: - Currency

    var displayCurrency: String { preferences.displayCurrency }

    func setDisplayCurrency(_ currency: String) {
        preferences.displayCurrency = currency
        reconvert()
        evaluateAlerts()
    }

    /// Currencies offered in Settings: the ECB's once loaded, plus those billed.
    var availableCurrencies: [String] {
        let billed = fetched.values.flatMap(\.values).map(\.currency)
        return Array(Set((rates?.currencies ?? ["USD", "EUR"]) + billed + [displayCurrency])).sorted()
    }

    /// Amount of `currency` in the display currency, or nil without a rate.
    func toDisplay(_ amount: Double, from currency: String) -> Double? {
        currency == displayCurrency ? amount : rates?.convert(amount, from: currency, to: displayCurrency)
    }

    private func reconvert() {
        let target = displayCurrency
        reports = fetched.mapValues { byPeriod in
            byPeriod.mapValues { r in
                guard let rate = rates?.rate(from: r.currency, to: target) else { return r }
                return r.converted(to: target, rate: rate)
            }
        }
    }

    /// Fetches the day's ECB rates when the cached ones are older than a day.
    func refreshRates() async {
        if let rates, let date = try? Date(rates.date, strategy: .iso8601.year().month().day()),
           Date.now.timeIntervalSince(date) < 36 * 3600 { return }
        guard let fresh = try? await ExchangeRates.fetch() else { return }
        rates = fresh
        storage.save(rates: fresh)
        reconvert()
        evaluateAlerts()
    }

    /// Accounts whose reports cannot be shown in the display currency yet.
    func unconvertedAccounts(_ period: BillingPeriod? = nil) -> [Account] {
        accounts.filter { a in report(a.id, period).map { $0.currency != displayCurrency } ?? false }
    }

    // MARK: - Forecasts and budgets

    func forecast(_ report: CostReport) -> Double? {
        report.forecast(paceDays: preferences.forecastPaceDays)
    }

    /// The account's budget in the display currency.
    func budget(_ account: Account) -> Double? {
        guard let amount = account.monthlyBudget, amount > 0 else { return nil }
        let currency = account.budgetCurrency ?? fetched[account.id]?.values.first?.currency ?? displayCurrency
        return toDisplay(amount, from: currency)
    }

    func budget(_ project: SideProject) -> Double? {
        guard let money = project.monthlyBudget, money.amount > 0 else { return nil }
        return toDisplay(money.amount, from: money.currency)
    }

    // MARK: - Reading

    var periods: [BillingPeriod] { BillingPeriod.recent(preferences.monthsToLoad) }

    func account(_ id: UUID) -> Account? { accounts.first { $0.id == id } }

    func report(_ id: UUID, _ period: BillingPeriod? = nil) -> CostReport? {
        reports[id]?[period ?? self.period]
    }

    /// Periods a provider can report: past months only as far back as its API keeps them.
    func periods(for account: Account) -> [BillingPeriod] {
        guard let months = account.provider.monthsOfHistory else { return periods }
        return Array(periods.suffix(months + 1))
    }

    /// Reports of the loaded months, oldest first.
    func history(_ id: UUID) -> [CostReport] {
        periods.compactMap { reports[id]?[$0] }
    }

    var selectedAccount: Account? {
        if case .account(let id) = selection { return account(id) }
        return nil
    }

    var isLoadingAny: Bool { status.values.contains { $0.isLoading } }

    func lastUpdated(_ id: UUID) -> Date? {
        reports[id]?.values.map(\.generatedAt).max()
    }

    // MARK: - Fetching

    func refresh(_ id: UUID) async {
        guard let account = account(id), account.isEnabled, status[id]?.isLoading != true else { return }
        status[id] = .loading("Connecting…")
        do {
            let provider = try ProviderFactory.make(for: account, credentials: credentials,
                                                    options: FetchOptions(environments: preferences.environments, pricing: preferences.pricing))
            let new = try await provider.fetchReports(for: periods(for: account)) { [weak self] message in
                Task { @MainActor in
                    if self?.status[id]?.isLoading == true { self?.status[id] = .loading(message) }
                }
            }
            var merged = fetched[id] ?? [:]
            for r in new { merged[r.period] = r }
            fetched[id] = merged
            reconvert()
            storage.save(reports: Array(merged.values).sorted { $0.period < $1.period }, for: id)
            status[id] = .idle
            evaluateAlerts()
        } catch {
            status[id] = .failed(error.localizedDescription)
        }
    }

    func refreshAll() async {
        await refreshRates()
        await withTaskGroup(of: Void.self) { group in
            for account in accounts where account.isEnabled {
                group.addTask { await self.refresh(account.id) }
            }
        }
    }

    /// Refreshes stale accounts now, then keeps them fresh at the configured interval.
    func startAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await refreshRates()
                let hours = preferences.refreshIntervalHours
                for account in accounts where account.isEnabled {
                    let interval = max(hours, account.provider.minimumAutoRefreshHours, 1)
                    let threshold = Date.now.addingTimeInterval(-Double(interval) * 3600)
                    let missing = periods(for: account).contains { reports[account.id]?[$0] == nil }
                    if missing || (hours > 0 && (lastUpdated(account.id) ?? .distantPast) < threshold) {
                        Task { await self.refresh(account.id) }
                    }
                }
                try? await Task.sleep(for: .seconds(15 * 60))
            }
        }
    }

    // MARK: - Accounts

    func add(_ account: Account, secrets: [String: String]) throws {
        try saveSecrets(secrets, for: account)
        accounts.append(account)
        storage.save(accounts: accounts)
        selection = .account(account.id)
        Task { await refresh(account.id) }
    }

    func update(_ account: Account, secrets: [String: String]) throws {
        try saveSecrets(secrets, for: account)
        guard let index = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[index] = account
        storage.save(accounts: accounts)
        Task { await refresh(account.id) }
    }

    /// Sets a budget typed in the display currency.
    func setBudget(_ budget: Double?, for id: UUID) {
        guard let index = accounts.firstIndex(where: { $0.id == id }) else { return }
        accounts[index].monthlyBudget = budget
        accounts[index].budgetCurrency = displayCurrency
        storage.save(accounts: accounts)
        evaluateAlerts()
    }

    func remove(_ id: UUID) {
        guard let account = account(id) else { return }
        credentials.removeAll(for: id, keys: account.provider.fields.map(\.key))
        accounts.removeAll { $0.id == id }
        fetched[id] = nil
        reports[id] = nil
        status[id] = nil
        storage.removeReports(id)
        storage.save(accounts: accounts)
        if selection == .account(id) { selection = .overview }
    }

    func moveAccounts(from source: IndexSet, to destination: Int) {
        accounts.move(fromOffsets: source, toOffset: destination)
        storage.save(accounts: accounts)
    }

    /// Links every usable Scaleway CLI profile not already linked.
    @discardableResult
    func importScalewayProfiles() -> Int {
        guard let config = ScalewayCLIConfig.load() else { return 0 }
        let linked = Set(accounts.compactMap { a -> String? in
            if case .scalewayProfile(let name) = a.credentialSource { return name }
            return nil
        })
        var added = 0
        for profile in config.profiles where profile.isUsable && !linked.contains(profile.name) {
            // The top-level "default" profile often duplicates a named one.
            if profile.name == "default", config.profiles.contains(where: { $0.name != "default" && $0.secretKey == profile.secretKey }) { continue }
            let account = Account(name: profile.name.replacingOccurrences(of: "-", with: " ").capitalized, provider: .scaleway,
                                  settings: ["organization_id": profile.organizationID ?? ""],
                                  credentialSource: .scalewayProfile(profile.name))
            accounts.append(account)
            added += 1
            Task { await refresh(account.id) }
        }
        storage.save(accounts: accounts)
        if added > 0, let last = accounts.last { selection = .account(last.id) }
        return added
    }

    /// Links every AWS CLI profile holding access keys that is not already linked.
    @discardableResult
    func importAWSProfiles() -> Int {
        guard let config = AWSCLIConfig.load() else { return 0 }
        let linked = Set(accounts.compactMap { a -> String? in
            if case .awsProfile(let name) = a.credentialSource { return name }
            return nil
        })
        var added = 0
        for profile in config.profiles where profile.isUsable && !linked.contains(profile.name) {
            if profile.name == "default", config.profiles.contains(where: { $0.name != "default" && $0.accessKeyID == profile.accessKeyID }) { continue }
            let name = profile.name == "default" ? "AWS" : "AWS \(profile.name.replacingOccurrences(of: "-", with: " ").capitalized)"
            let account = Account(name: name, provider: .aws, credentialSource: .awsProfile(profile.name))
            accounts.append(account)
            added += 1
            Task { await refresh(account.id) }
        }
        storage.save(accounts: accounts)
        if added > 0, let last = accounts.last { selection = .account(last.id) }
        return added
    }

    // MARK: - Side projects

    /// Provider projects of every account for `period`, grouped into side
    /// projects. Accounts not in the display currency are left out.
    func rollup(_ period: BillingPeriod? = nil) -> ProjectRollup {
        let entries = accounts.compactMap { a in report(a.id, period).flatMap { $0.currency == displayCurrency ? (a, $0) : nil } }
        return ProjectRollup(projects: projects, reports: entries)
    }

    /// Each item's cost scaled by its account's forecast-to-date ratio.
    func forecast(of projectID: String, in rollup: ProjectRollup) -> Double? {
        let items = rollup.items(in: projectID == ProjectRollup.unassigned ? nil : projectID)
        var total = 0.0, any = false
        for item in items {
            guard let r = report(item.account.id, .current()), r.billed > 0, let f = forecast(r) else {
                total += item.node.cost
                continue
            }
            any = true
            total += item.node.cost * f / r.billed
        }
        return any ? total : nil
    }

    func save(_ project: SideProject) {
        if let index = projects.firstIndex(where: { $0.id == project.id }) { projects[index] = project } else { projects.append(project) }
        storage.save(projects: projects)
        evaluateAlerts()
    }

    func removeProject(_ id: String) {
        projects.removeAll { $0.id == id }
        storage.save(projects: projects)
        if preferences.menuBarScope == "project:\(id)" { preferences.menuBarScope = "all" }
    }

    func moveProjects(from source: IndexSet, to destination: Int) {
        projects.move(fromOffsets: source, toOffset: destination)
        storage.save(projects: projects)
    }

    /// Puts a provider project in a side project by hand, or back to keyword matching with nil.
    func assign(_ itemKey: String, to projectID: String?) {
        for i in projects.indices {
            projects[i].items.removeAll { $0 == itemKey }
            if projects[i].id == projectID { projects[i].items.append(itemKey) }
        }
        storage.save(projects: projects)
    }

    // MARK: - Alerts

    /// Notifies once per budget threshold, forecast overrun and spike.
    func evaluateAlerts() {
        guard preferences.alertsEnabled, notifier.isAvailable else { return }
        let current = BillingPeriod.current()
        var subjects: [AlertSubject] = []
        for account in accounts where account.isEnabled {
            guard let r = report(account.id, current), r.currency == displayCurrency else { continue }
            let history = [r] + (report(account.id, current.previous).map { [$0] } ?? [])
            subjects.append(AlertSubject(id: "account:\(account.id.uuidString)", name: account.name, currency: displayCurrency,
                                         billed: r.billed, forecast: forecast(r), budget: budget(account),
                                         days: SpendAlerts.days(history)))
        }
        let rollup = rollup(current)
        for project in projects {
            guard let budget = budget(project) else { continue }
            subjects.append(AlertSubject(id: "project:\(project.id)", name: project.name, currency: displayCurrency,
                                         billed: rollup.cost(of: project.id), forecast: forecast(of: project.id, in: rollup), budget: budget))
        }
        let alerts = subjects.flatMap { SpendAlerts.evaluate($0, period: current, rules: preferences.alertRules) }
        notifier.send(alerts)
    }

    func setAlertsEnabled(_ enabled: Bool) async {
        preferences.alertsEnabled = enabled ? await notifier.requestAuthorization() : false
        evaluateAlerts()
    }

    var canNotify: Bool { notifier.isAvailable }

    func addDemoAccount() {
        try? add(Account(name: "Acme Corp (demo)", provider: .demo, credentialSource: .none), secrets: [:])
    }

    private func saveSecrets(_ secrets: [String: String], for account: Account) throws {
        guard account.credentialSource == .keychain else { return }
        for (key, value) in secrets { try credentials.setSecret(value, key, for: account.id) }
    }
}
