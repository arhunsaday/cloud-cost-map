import Foundation

/// JSON over HTTPS with a fixed set of headers (usually a bearer token), and
/// API error bodies turned into readable `ProviderError`s.
struct RESTClient: Sendable {
    var baseURL: URL
    var headers: [String: String]
    var session: URLSession = .shared

    func data(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) async throws -> Data {
        try await response(path, query: query, method: method, body: body).data
    }

    /// The body and the response, for APIs that answer more than 200 (202 with Retry-After…).
    func response(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil) async throws -> (data: Data, http: HTTPURLResponse) {
        var components = URLComponents(url: path.isEmpty ? baseURL : baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 60
        request.setValue("CloudCostMap/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ProviderError.invalidResponse("not HTTP") }
        guard (200..<300).contains(http.statusCode) else { throw Self.error(status: http.statusCode, data: data) }
        return (data, http)
    }

    func json(_ path: String, query: [URLQueryItem] = []) async throws -> JSONValue {
        try JSONValue.parse(try await data(path, query: query))
    }

    func post(_ path: String, json body: some Encodable) async throws -> JSONValue {
        try JSONValue.parse(try await data(path, method: "POST", body: try JSONEncoder().encode(body)))
    }

    /// The message of the usual error shapes: `{"error": {"message"}}`,
    /// `{"error": "…"}`, `{"message"}`, `{"errors": [{"message"}]}`.
    static func error(status: Int, data: Data) -> ProviderError {
        let json = try? JSONValue.parse(data)
        let message = json?["error"]["message"].string ?? json?["error"].string ?? json?["message"].string
            ?? json?["errors"].array.first?["message"].string ?? String(decoding: data.prefix(200), as: UTF8.self)
        return .http(status: status, message: message)
    }
}

extension Date {
    /// "2026-12-01T00:00:00Z".
    var iso8601: String { formatted(.iso8601) }
}

extension Calendar {
    /// Gregorian in UTC: provider APIs bucket days in UTC.
    static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
}
