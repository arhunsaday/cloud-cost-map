import Foundation
import Synchronization
import Testing
@testable import CloudCostCore

/// Railway rejects a client running more than 16 usage queries at once.
@Suite struct RailwayConcurrencyTests {
    @Test func usageQueriesStayUnderRailwayLimit() async throws {
        URLProtocol.registerClass(RailwayStub.self)
        defer { URLProtocol.unregisterClass(RailwayStub.self) }

        let account = Account(name: "Railway", provider: .railway)
        let provider = try RailwayProvider(account: account, credentials: TokenStore(), options: FetchOptions())
        let reports = try await provider.fetchReports(for: BillingPeriod.recent(6)) { _ in }

        let state = RailwayStub.state.withLock { $0 }
        #expect(reports.count == 6)
        #expect(state.usageQueries == 18)
        #expect(state.peak <= RailwayProvider.maxConcurrentUsageQueries)
    }
}

private struct TokenStore: CredentialStore {
    func secret(_ key: String, for account: UUID) -> String? { key == "token" ? "t" : nil }
    func setSecret(_ value: String?, _ key: String, for account: UUID) throws {}
}

/// Answers Railway GraphQL calls with three workspaces and empty usage, holding
/// each usage query briefly so concurrent ones overlap.
private final class RailwayStub: URLProtocol, @unchecked Sendable {
    struct State { var inFlight = 0, peak = 0, usageQueries = 0 }
    static let state = Mutex(State())

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "backboard.railway.com" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = request.httpBodyStream.map(Self.read) ?? request.httpBody ?? Data()
        let isUsage = String(decoding: body, as: UTF8.self).contains("usage(")
        if isUsage {
            Self.state.withLock { $0.inFlight += 1; $0.peak = max($0.peak, $0.inFlight); $0.usageQueries += 1 }
        }
        let reply = isUsage ? #"{"data":{"usage":[]}}"#
            : #"{"data":{"me":{"workspaces":[{"id":"w1","name":"A"},{"id":"w2","name":"B"},{"id":"w3","name":"C"}]}}}"#
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
            if isUsage { Self.state.withLock { $0.inFlight -= 1 } }
            let response = HTTPURLResponse(url: self.request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(reply.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            guard n > 0 else { break }
            data.append(buffer, count: n)
        }
        return data
    }
}
