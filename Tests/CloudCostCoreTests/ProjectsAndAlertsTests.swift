import Foundation
import Testing
@testable import CloudCostCore

private let december = BillingPeriod(year: 2026, month: 12)

private func report(_ account: Account, _ projects: [(id: String, name: String, cost: Double)], daily: [DailyCost] = [],
                    period: BillingPeriod = december) -> CostReport {
    let charges = projects.map { UsageCharge(projectID: $0.id, projectName: $0.name, service: "Compute", item: "x", group: "compute", amount: $0.cost) }
    var r = UsageReportBuilder.report(accountID: account.id, period: period, currency: "USD", charges: charges)
    r.daily = daily
    return r
}

@Suite struct ProjectRollupTests {
    let vercel = Account(name: "Vercel", provider: .vercel)
    let railway = Account(name: "Railway", provider: .railway)
    let demo = Account(name: "Acme", provider: .demo)

    func entries() -> [(account: Account, report: CostReport)] {
        [(vercel, report(vercel, [("prj_1", "saas-web", 10), ("prj_2", "blog", 3)])),
         (railway, report(railway, [("p1", "SaaS API", 7), ("p2", "scraper", 4)]))]
    }

    @Test func keywordsGroupAcrossProvidersWithoutDoubleCounting() {
        let rollup = ProjectRollup(projects: [SideProject(id: "saas", name: "SaaS"), SideProject(id: "blog", name: "Blog")],
                                   reports: entries())
        #expect(rollup.cost(of: "saas") == 17)
        #expect(rollup.cost(of: "blog") == 3)
        #expect(rollup.cost(of: ProjectRollup.unassigned) == 4)
        #expect(rollup.root.cost == 24)
        // Same provider node ids in two accounts stay distinct.
        #expect(Set(rollup.root.flattened().map(\.node.id)).count == rollup.root.flattened().count)
    }

    @Test func manualAssignmentWinsOverKeywords() {
        let key = ProjectRollup.itemKey(account: vercel.id, nodeID: "proj/prj_1")
        let rollup = ProjectRollup(projects: [SideProject(id: "saas", name: "SaaS"), SideProject(id: "other", name: "Other", items: [key])],
                                   reports: entries())
        #expect(rollup.cost(of: "saas") == 7)
        #expect(rollup.cost(of: "other") == 10)
        #expect(rollup.items(in: "other").first?.isAssigned == true)
    }

    @Test func wholeAccountWinsOverKeywordsButNotOverItsAssignedProjects() {
        let blogItem = ProjectRollup.itemKey(account: railway.id, nodeID: "proj/p2")
        let rollup = ProjectRollup(projects: [SideProject(id: "saas", name: "SaaS", items: [railway.id.uuidString]),
                                              SideProject(id: "blog", name: "Blog", items: [blogItem])],
                                   reports: entries())
        // Railway's SaaS API 7 by account; scraper 4 by hand to Blog; Vercel saas-web 10 by keyword.
        #expect(rollup.cost(of: "saas") == 17)
        #expect(rollup.cost(of: "blog") == 7)
        #expect(rollup.items(in: "saas").contains { $0.node.name == "SaaS API" && $0.isAssigned })
        #expect(rollup.cost(of: ProjectRollup.unassigned) == 0)
    }

    @Test func keywordsAreWholeWords() {
        #expect(SideProject(name: "api").matches("saas-api"))
        #expect(!SideProject(name: "api").matches("rapid"))
        #expect(SideProject(name: "x", keywords: ["saas api"]).matches("SaaS API"))
        #expect(!SideProject(name: "x", keywords: ["saas api"]).matches("saas-web"))
    }

    @Test func accountsWithoutProjectsCountAsOneItem() {
        let demoReport = CostReport(accountID: demo.id, period: december, currency: "USD", billed: 5, gross: 5, credits: 0, lines: [],
                                    views: [CostView(id: CostView.service, title: "S", symbol: "x", root: .group(id: "svc", name: "All", children: [CostNode(id: "a", name: "a", cost: 5)]))])
        let rollup = ProjectRollup(projects: [SideProject(name: "Acme")], reports: [(demo, demoReport)])
        #expect(rollup.items.count == 1)
        #expect(rollup.items[0].node.name == "Acme")
        #expect(rollup.cost(of: ProjectRollup.unassigned) == 0)
        #expect(rollup.root.cost == 5)
    }
}

@Suite struct SpendAlertTests {
    func subject(billed: Double, forecast: Double? = nil, budget: Double? = 100, days: [Double] = []) -> AlertSubject {
        AlertSubject(id: "account:x", name: "Vercel", currency: "USD", billed: billed, forecast: forecast, budget: budget,
                     days: days.enumerated().map { DayCost(date: "2026-12-\(String(format: "%02d", $0.offset + 1))", amount: $0.element) })
    }

    @Test func onlyTheHighestBudgetThreshold() {
        let alerts = SpendAlerts.evaluate(subject(billed: 120), period: december, rules: AlertRules())
        #expect(alerts.map(\.key) == ["budget:account:x:2026-12:100"])
        #expect(SpendAlerts.evaluate(subject(billed: 85), period: december, rules: AlertRules()).map(\.key) == ["budget:account:x:2026-12:80"])
        #expect(SpendAlerts.evaluate(subject(billed: 50), period: december, rules: AlertRules()).isEmpty)
        #expect(SpendAlerts.evaluate(subject(billed: 500, budget: nil), period: december, rules: AlertRules()).isEmpty)
    }

    @Test func forecastOverBudgetBeforeTheSpend() {
        let alerts = SpendAlerts.evaluate(subject(billed: 40, forecast: 130), period: december, rules: AlertRules())
        #expect(alerts.map(\.kind) == [.forecast])
        var rules = AlertRules()
        rules.forecastOverBudget = false
        #expect(SpendAlerts.evaluate(subject(billed: 40, forecast: 130), period: december, rules: rules).isEmpty)
    }

    @Test func spikeAgainstTheMedian() {
        let calm = Array(repeating: 2.0, count: 10)
        let spike = SpendAlerts.evaluate(subject(billed: 0, budget: nil, days: calm + [9]), period: december, rules: AlertRules())
        #expect(spike.map(\.key) == ["spike:account:x:2026-12-11"])
        #expect(spike.first?.body.contains("5×") == true)
        // Below the multiplier, below the minimum, or too little history: nothing.
        #expect(SpendAlerts.evaluate(subject(billed: 0, budget: nil, days: calm + [5.5]), period: december, rules: AlertRules()).isEmpty)
        #expect(SpendAlerts.evaluate(subject(billed: 0, budget: nil, days: Array(repeating: 0.5, count: 10) + [4]), period: december, rules: AlertRules()).isEmpty)
        #expect(SpendAlerts.evaluate(subject(billed: 0, budget: nil, days: [2, 2, 2, 50]), period: december, rules: AlertRules()).isEmpty)
    }

    @Test func daysFillGapsAcrossMonthsAndSkipToday() {
        let account = Account(name: "A", provider: .openai)
        let nov = report(account, [], daily: [DailyCost(day: 29, amount: 1), DailyCost(day: 30, amount: 2)], period: BillingPeriod(year: 2026, month: 11))
        let dec = report(account, [], daily: [DailyCost(day: 2, amount: 4), DailyCost(day: 3, amount: 8)])
        let now = Calendar.utc.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9))!
        let days = SpendAlerts.days([dec, nov], before: now, calendar: .utc)
        #expect(days.map(\.date) == ["2026-11-29", "2026-11-30", "2026-12-01", "2026-12-02"])
        #expect(days.map(\.amount) == [1, 2, 0, 4])
    }
}
