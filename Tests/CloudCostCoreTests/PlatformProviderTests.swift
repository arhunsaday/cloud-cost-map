import Foundation
import Testing
@testable import CloudCostCore

private let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!
private let december = BillingPeriod(year: 2026, month: 12)
private let november = BillingPeriod(year: 2026, month: 11)

private func json(_ path: String) throws -> JSONValue {
    try JSONValue.parse(Data(contentsOf: fixtures.appending(path: path)))
}

private func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.000_1 }

/// Every view of a report adds up to its gross, and billed = gross + credits.
private func expectConsistent(_ r: CostReport, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(close(r.billed, r.gross + r.credits), sourceLocation: sourceLocation)
    for view in r.views {
        #expect(close(view.root.cost, r.gross), "\(view.id) sums to \(view.root.cost), not \(r.gross)", sourceLocation: sourceLocation)
    }
    #expect(close(r.lines.reduce(0) { $0 + $1.amount }, r.gross), sourceLocation: sourceLocation)
}

@Suite struct OpenAITests {
    func reports() throws -> [CostReport] {
        OpenAIAttribution(projects: ["proj_a": "saas", "proj_b": "chatbot"])
            .reports(accountID: UUID(), periods: [november, december], pages: try json("openai/costs.json").array)
    }

    @Test func splitsPagesIntoMonthsAndDays() throws {
        let (nov, dec) = try (reports()[0], reports()[1])
        #expect(nov.currency == "USD")
        #expect(close(nov.billed, 2))
        #expect(close(dec.billed, 7))
        #expect(dec.daily == [DailyCost(day: 1, amount: 5), DailyCost(day: 2, amount: 2)])
        expectConsistent(nov)
        expectConsistent(dec)
    }

    @Test func groupsByProjectThenModel() throws {
        let root = try #require(reports()[1].views.first)
        #expect(root.id == CostView.project)
        #expect(root.root.find("proj/proj_a")?.name == "saas")
        #expect(close(root.root.find("proj/proj_b/gpt-4.1")?.cost ?? 0, 4.25))
        #expect(root.root.find("proj/proj_b/gpt-4.1")?.children.count == 2)
        // A result without project id lands in its own bucket.
        #expect(root.root.find("proj/none")?.name == "No project")
        #expect(close(root.root.find("proj/none")?.cost ?? 0, 0.75))
    }

    @Test func modelFromLineItem() {
        #expect(OpenAIAttribution.model(of: "gpt-4o-mini-2024-07-18, cached input") == "gpt-4o-mini-2024-07-18")
        #expect(OpenAIAttribution.model(of: "web search tool calls") == "web search tool calls")
    }
}

@Suite struct VercelTests {
    func reports() throws -> [CostReport] {
        let rows = try VercelAttribution.parseLines(Data(contentsOf: fixtures.appending(path: "vercel/charges.jsonl")))
        return VercelAttribution().reports(accountID: UUID(), periods: [november, december], rows: rows)
    }

    @Test func purchasesAreFixedAndCreditsNegative() throws {
        let dec = try reports()[1]
        #expect(close(dec.gross, 28))
        #expect(close(dec.fixed, 20))
        #expect(close(dec.credits, -1))
        #expect(close(dec.billed, 27))
        // The plan is not usage: it stays out of the daily series.
        #expect(dec.daily == [DailyCost(day: 1, amount: 2.5), DailyCost(day: 2, amount: 5.5)])
        expectConsistent(dec)
        #expect(close(try reports()[0].billed, 7))
    }

    @Test func projectsComeFromTags() throws {
        let root = try #require(reports()[1].view(CostView.project)).root
        #expect(root.children.map(\.name).sorted() == ["Team-wide", "api", "web"])
        #expect(close(root.find("proj/prj_web")?.cost ?? 0, 4))
        #expect(close(root.find("proj/prj_web/Vercel Functions")?.cost ?? 0, 1.5))
        #expect(try reports()[1].views.contains { $0.id == CostView.region })
    }

    @Test func tagsSentAsAString() {
        #expect(VercelAttribution.tags(.string(#"{"ProjectId":"prj_1","ProjectName":"blog"}"#))["ProjectName"] == "blog")
        #expect(VercelAttribution.tags(.null).isEmpty)
    }
}

@Suite struct CloudflareTests {
    func reports(rows: [JSONValue]? = nil) throws -> [CostReport] {
        CloudflareAttribution(plans: 5).reports(accountID: UUID(), periods: [november, december],
                                                rows: try rows ?? json("cloudflare/usage.json")["result"].array)
    }

    @Test func usagePerZoneWithPlans() throws {
        let dec = try reports()[1]
        #expect(close(dec.billed, 7))
        #expect(close(dec.fixed, 5))
        #expect(dec.daily == [DailyCost(day: 1, amount: 0.3), DailyCost(day: 2, amount: 1.65), DailyCost(day: 3, amount: 0.05)])
        let root = try #require(dec.view(CostView.project)).root
        #expect(root.find("proj/zone1")?.name == "example.com")
        #expect(close(root.find("proj/none")?.cost ?? 0, 6.95))
        #expect(root.find("proj/none/R2")?.colorKey == "storage")
        expectConsistent(dec)
        #expect(close(try reports()[0].billed, 14.99))
    }

    @Test func rowsReturnedByTwoMonthQueriesCountOnce() throws {
        let rows = try json("cloudflare/usage.json")["result"].array
        #expect(close(try reports(rows: rows + rows)[1].billed, 7))
    }
}

@Suite struct UpstashTests {
    func report() throws -> CostReport {
        let data = try json("upstash/redis.json")
        guard case .object(let stats) = data["stats"] else { throw ProviderError.invalidResponse("fixture") }
        return UpstashAttribution().report(accountID: UUID(), period: december, databases: data["databases"].array, stats: stats)
    }

    @Test func monthTotalKeptWithRecentDays() throws {
        let r = try report()
        #expect(close(r.billed, 4.5))
        // Last month's day is dropped from the series; the rest of the month stays undated.
        #expect(r.daily == [DailyCost(day: 1, amount: 0.5), DailyCost(day: 2, amount: 0.7)])
        #expect(close(r.view(CostView.project)?.root.find("proj/db1")?.cost ?? 0, 4.2))
        #expect(r.view(CostView.project)?.root.find("proj/db3") == nil)
        expectConsistent(r)
    }

    @Test func flagsDatabasesNobodyUses() throws {
        let finding = try #require(report().findings.first)
        #expect(finding.kind == .reclaim)
        #expect(finding.nodeIDs == ["proj/db2"])
        #expect(close(finding.amount, 0.3))
    }
}

@Suite struct RailwayTests {
    func report(pricing: RailwayPricing = .init()) throws -> CostReport {
        let data = try json("railway/usage.json")
        return RailwayAttribution(pricing: pricing).report(accountID: UUID(), period: december, workspaces: data["workspaces"].array,
                                                           usage: ["ws1": data["usage"]["ws1"].array])
    }

    @Test func pricesUsageAndCountsThePlanAsIncludedUsage() throws {
        let r = try report()
        #expect(r.isEstimate)
        // 2 vCPU + 2 memory + 0.5 egress + 0.15 volume + 1 staging memory.
        #expect(close(r.gross - r.fixed, 5.65))
        #expect(close(r.fixed, 5))
        #expect(close(r.includedUsage, 5))
        #expect(close(r.billed, 5.65))
        expectConsistent(r)
    }

    @Test func pricesComeFromSettings() throws {
        var pricing = RailwayPricing()
        pricing.vcpuPerMonth = 40
        #expect(close(try report(pricing: pricing).gross - 5, 7.65))
    }

    @Test func environmentsAndFindings() throws {
        let r = try report()
        let env = try #require(r.views.first { $0.id == CostView.environment }).root
        #expect(close(env.find("env/prod")?.cost ?? 0, 4.65))
        #expect(close(env.find("env/staging")?.cost ?? 0, 1))
        #expect(r.findings.contains { $0.title == "Non-production environments" && close($0.amount, 1) })
        #expect(r.findings.contains { $0.title == "No hard usage limit" })
        #expect(r.view(CostView.project)?.root.find("proj/p1/api") != nil)
    }
}

@Suite struct SupabaseTests {
    let now = ISO8601DateFormatter().date(from: "2026-12-16T00:00:00Z")!

    func report() throws -> CostReport {
        let data = try json("supabase/estimate.json")
        guard case .object(let addons) = data["addons"] else { throw ProviderError.invalidResponse("fixture") }
        return SupabaseAttribution().report(accountID: UUID(), period: december, organizations: data["organizations"].array,
                                            projects: data["projects"].array, addons: addons, now: now)
    }

    @Test func planAddonsAndComputeHours() throws {
        let r = try report()
        // Pro plan and a monthly IPv4 are fixed; Small compute for 360 h, default Micro for 240 h since creation.
        #expect(close(r.fixed, 29))
        #expect(close(r.gross - r.fixed, 360 * 0.0206 + 240 * 0.01344))
        #expect(close(r.credits, -10))
        #expect(r.view(CostView.project)?.root.find("proj/ref3") == nil)
        expectConsistent(r)
    }

    @Test func flagsComputeOutsideProduction() throws {
        let finding = try #require(report().findings.first { $0.title == "Compute outside production" })
        #expect(close(finding.amount, 240 * 0.01344))
    }
}

@Suite struct NeonTests {
    func report(_ period: BillingPeriod, pricing: NeonPricing = .init()) throws -> CostReport {
        let data = try json("neon/consumption.json")
        let names = Dictionary(uniqueKeysWithValues: ["blog-123", "shop-456"].map { ($0, data["names"][$0].string ?? "") })
        return NeonAttribution(pricing: pricing).report(accountID: UUID(), period: period, projects: data["projects"].array, names: names)
    }

    @Test func pastMonthPricesUsageBeyondAllowances() throws {
        let r = try report(november)
        #expect(r.isEstimate)
        #expect(r.daily.isEmpty)
        // 100 CU-h at Launch 10.60 + 2 GB-month 0.70 + 100 GB past the free 500 GB 9.00
        // + 3 branches past the 9 included for 720 h, at 1.50 per 744 branch-hours 4.354839.
        #expect(close(r.billed, 24.654_839))
        #expect(r.findings.contains { $0.title == "Extra branches" && close($0.amount, 4.354_839) })
        expectConsistent(r)
    }

    @Test func runningMonthByDayWithTransferAllowanceCrossedOnDayTwo() throws {
        let r = try report(december)
        // blog: 2 + 1 CU-h at Launch, 100 GB of transfer past 500 GB on day 2.
        // shop: 1 CU-h at Scale 0.222, 10 GB private 0.10, 2 extra branches for 24 h 0.096774.
        #expect(close(r.billed, 9.736_774))
        #expect(r.daily.count == 2)
        #expect(close(r.cost(onDay: 1) ?? 0, 0.630_774))
        #expect(close(r.cost(onDay: 2) ?? 0, 9.106))
        let projects = try #require(r.view(CostView.project)).root.children.map(\.name)
        #expect(Set(projects) == ["blog", "shop"])
        expectConsistent(r)
    }

    @Test func ratesComeFromSettings() throws {
        var pricing = NeonPricing()
        pricing.scaleComputePerCUHour = 1.222
        #expect(close(try report(december, pricing: pricing).billed, 10.736_774))
    }
}

@Suite struct FlyTests {
    func report() throws -> CostReport {
        let data = try json("fly/usage.json")
        return FlyAttribution().report(accountID: UUID(), period: december, apps: data["apps"]["usage"].array,
                                       services: data["services"]["usage"].array)
    }

    @Test func appsOneByOneAndOtherServicesOnce() throws {
        let r = try report()
        #expect(!r.isEstimate)
        // blog-web 5.125 + shop-api 3 + Sprites 1.50 + Other 0.50; the apps service is not counted twice.
        #expect(close(r.billed, 10.125))
        let project = try #require(r.view(CostView.project)).root
        #expect(Set(project.children.map(\.name)) == ["blog-web", "shop-api", "Sprites", "Other"])
        #expect(close(project.find("proj/blog-web")?.cost ?? 0, 5.125))
        expectConsistent(r)
    }

    @Test func productsLandInTheirGroups() {
        #expect(FlyAttribution.group("Machines") == "compute")
        #expect(FlyAttribution.group("Volumes") == "storage")
        #expect(FlyAttribution.group("Data transfer") == "network")
        #expect(FlyAttribution.group("IPv4 addresses") == "network")
        #expect(FlyAttribution.group("Managed Postgres") == "db")
        #expect(FlyAttribution.group("SSL certificates") == "other")
    }
}
