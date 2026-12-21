import Foundation
import Synchronization
import Testing
@testable import CloudCostCore

/// Fly.io serves billing on fly.io (api.fly.io answers 404) and, like flyctl,
/// takes `fly tokens create` tokens without their FlyV1 scheme.
@Suite struct FlyRequestTests {
    @Test func billingGoesToFlyIOWithTheTokenAsBearer() async throws {
        URLProtocol.registerClass(FlyStub.self)
        defer { URLProtocol.unregisterClass(FlyStub.self) }

        let account = Account(name: "Fly", provider: .fly, settings: ["organization": "my-org"])
        let provider = try FlyProvider(account: account, credentials: FlyTokenStore())
        let reports = try await provider.fetchReports(for: [BillingPeriod(containing: .now, calendar: .utc)]) { _ in }

        let requests = FlyStub.requests.withLock { $0 }
        #expect(reports.count == 1)
        #expect(requests.count == 2)
        for r in requests {
            #expect(r.url?.host() == "fly.io")
            #expect(r.url?.path() == "/api/v1/organizations/my-org/billing/usage")
            #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer fm2_abc,fm2_def")
        }
    }
}

private struct FlyTokenStore: CredentialStore {
    func secret(_ key: String, for account: UUID) -> String? { key == "token" ? " FlyV1 fm2_abc,fm2_def\n" : nil }
    func setSecret(_ value: String?, _ key: String, for account: UUID) throws {}
}

/// Answers any fly.io host with an empty usage and records the requests.
private final class FlyStub: URLProtocol, @unchecked Sendable {
    static let requests = Mutex<[URLRequest]>([])

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host()?.hasSuffix("fly.io") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"usage_cents":0,"usage":[]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
