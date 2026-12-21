import Foundation
import Testing
@testable import CloudCostCore

@Suite struct ForecastTests {
    let december = BillingPeriod(year: 2026, month: 12)

    func at(_ day: Int, hour: Int = 0) -> Date {
        Calendar.utc.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    func report(billed: Double, gross: Double, credits: Double = 0, fixed: Double = 0, included: Double = 0,
                daily: [DailyCost] = []) -> CostReport {
        CostReport(accountID: UUID(), period: december, currency: "USD", billed: billed, gross: gross, credits: credits,
                   fixed: fixed, includedUsage: included, daily: daily, lines: [], views: [])
    }

    @Test func straightLineAppliesCreditsProportionally() throws {
        let f = try #require(report(billed: 50, gross: 60, credits: -10).forecast(now: at(16), calendar: .utc))
        #expect(abs(f - 50 / (15.0 / 31)) < 0.001)
    }

    @Test func fixedChargesAreNotExtrapolated() throws {
        let f = try #require(report(billed: 30, gross: 30, fixed: 20).forecast(now: at(11), calendar: .utc))
        #expect(abs(f - (20 + 10 / (10.0 / 31))) < 0.001)
    }

    @Test func includedUsageIsUsedUpBeforeAnythingIsAdded() throws {
        // Hobby plan: USD 5 fee including USD 5 of usage, USD 3 used after 10 days.
        let r = report(billed: 5, gross: 8, credits: -3, fixed: 5, included: 5)
        let f = try #require(r.forecast(now: at(11), calendar: .utc))
        #expect(abs(f - 3 / (10.0 / 31)) < 0.001)
        // Below the included amount for the whole month: the fee alone.
        let light = report(billed: 5, gross: 5.5, credits: -0.5, fixed: 5, included: 5)
        #expect(light.forecast(now: at(11), calendar: .utc) == 5)
    }

    @Test func paceFollowsRecentDays() throws {
        let daily = (1...10).map { DailyCost(day: $0, amount: 1) } + (11...15).map { DailyCost(day: $0, amount: 5) }
        let r = report(billed: 35, gross: 35, daily: daily)
        let now = at(16, hour: 12)
        let recent = try #require(r.forecast(now: now, paceDays: 5, calendar: .utc))
        let average = try #require(r.forecast(now: now, paceDays: 0, calendar: .utc))
        #expect(abs(recent - (35 + 5 * 15.5)) < 0.001)
        #expect(abs(average - 70) < 0.001)
    }

    @Test func noForecastForClosedMonthsOrTheFirstHours() {
        let r = report(billed: 10, gross: 10)
        #expect(r.forecast(now: at(1, hour: 6), calendar: .utc) == nil)
        #expect(r.forecast(now: Calendar.utc.date(from: DateComponents(year: 2027, month: 1, day: 5))!, calendar: .utc) == nil)
    }

    @Test func conversionScalesEveryAmount() {
        let node = CostNode.group(id: "root", name: "All", children: [CostNode(id: "a", name: "a", cost: 4), CostNode(id: "b", name: "b", cost: 6)])
        let r = CostReport(accountID: UUID(), period: december, currency: "EUR", billed: 9, gross: 10, credits: -1, fixed: 2,
                           daily: [DailyCost(day: 1, amount: 8)], lines: [CostLine(category: "c", product: "p", resource: "r", sku: "s", amount: 10)],
                           views: [CostView(id: "v", title: "V", symbol: "x", root: node)],
                           findings: [Finding(kind: .review, title: "t", note: "", amount: 4)])
        let usd = r.converted(to: "USD", rate: 1.5)
        #expect(usd.currency == "USD")
        #expect(usd.billed == 13.5 && usd.gross == 15 && usd.credits == -1.5 && usd.fixed == 3)
        #expect(usd.daily == [DailyCost(day: 1, amount: 12)])
        #expect(usd.lines[0].amount == 15)
        #expect(usd.views[0].root.cost == 15 && usd.views[0].root.find("b")?.cost == 9)
        #expect(usd.findings[0].amount == 6)
    }
}

@Suite struct ExchangeRatesTests {
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
      <gesmes:subject>Reference rates</gesmes:subject>
      <Cube><Cube time="2026-12-18">
        <Cube currency="USD" rate="1.0500"/><Cube currency="CAD" rate="1.4700"/><Cube currency="GBP" rate="0.8400"/>
      </Cube></Cube>
    </gesmes:Envelope>
    """

    @Test func parsesTheECBFeed() throws {
        let rates = try ExchangeRates.parse(Data(xml.utf8))
        #expect(rates.date == "2026-12-18")
        #expect(rates.currencies == ["CAD", "EUR", "GBP", "USD"])
    }

    @Test func convertsThroughTheEuro() throws {
        let rates = try ExchangeRates.parse(Data(xml.utf8))
        #expect(rates.convert(105, from: "USD", to: "EUR") == 100)
        #expect(abs((rates.convert(10, from: "USD", to: "CAD") ?? 0) - 14) < 0.000_1)
        #expect(rates.rate(from: "usd", to: "USD") == 1)
        #expect(rates.rate(from: "USD", to: "JPY") == nil)
    }

    @Test func rejectsAnythingElse() {
        #expect(throws: ProviderError.self) { try ExchangeRates.parse(Data("<html></html>".utf8)) }
    }
}

@Suite struct UsageReportBuilderTests {
    @Test func creditsIncludedUsageAndDailySeries() {
        let charges = [
            UsageCharge(projectID: "p1", projectName: "One", service: "Compute", item: "vCPU", group: "compute", amount: 3, day: 1),
            UsageCharge(projectID: "p1", projectName: "One", service: "Compute", item: "Memory", group: "compute", amount: 2, day: 2),
            UsageCharge(projectID: "", projectName: "Plan", service: "Plan", item: "Plan", group: "other", amount: 5, isFixed: true),
            UsageCharge(projectID: "", projectName: "Plan", service: "Credit", item: "Promo", group: "other", amount: -1),
        ]
        let r = UsageReportBuilder.report(accountID: UUID(), period: BillingPeriod(year: 2026, month: 12), currency: "USD",
                                          charges: charges, includedUsage: 4)
        #expect(r.gross == 10)
        #expect(r.fixed == 5)
        // The promo credit plus the 4 of usage the plan includes.
        #expect(r.credits == -5)
        #expect(r.billed == 5)
        #expect(r.daily == [DailyCost(day: 1, amount: 3), DailyCost(day: 2, amount: 2)])
        #expect(r.views.map(\.id) == [CostView.project, CostView.service])
        #expect(r.views[0].root.find("proj/p1/Compute")?.children.count == 2)
        #expect(r.views[0].root.find("proj/none")?.cost == 5)
    }
}
