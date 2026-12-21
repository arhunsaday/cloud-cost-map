import Foundation

/// Reference rates of the European Central Bank: one euro in each currency,
/// published every working day around 16:00 CET. Free, keyless, and enough to
/// add up bills in different currencies.
public struct ExchangeRates: Codable, Sendable, Hashable {
    /// The day the rates were published.
    public var date: String
    /// Units of each currency per euro. EUR itself is implied.
    public var perEuro: [String: Double]

    public init(date: String, perEuro: [String: Double]) {
        self.date = date
        self.perEuro = perEuro
    }

    public static let feedURL = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!

    /// Currencies an amount can be shown in, sorted.
    public var currencies: [String] { (Array(perEuro.keys) + ["EUR"]).sorted() }

    private func euroRate(_ currency: String) -> Double? {
        let code = currency.uppercased()
        return code == "EUR" ? 1 : perEuro[code]
    }

    /// Multiplier from `source` to `target`, or nil when either is unknown.
    public func rate(from source: String, to target: String) -> Double? {
        if source.uppercased() == target.uppercased() { return 1 }
        guard let s = euroRate(source), let t = euroRate(target), s > 0 else { return nil }
        return t / s
    }

    public func convert(_ amount: Double, from source: String, to target: String) -> Double? {
        rate(from: source, to: target).map { amount * $0 }
    }

    /// Parses the ECB daily XML feed.
    public static func parse(_ data: Data) throws -> ExchangeRates {
        let delegate = Parser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), let date = delegate.date, !delegate.rates.isEmpty else {
            throw ProviderError.invalidResponse("ECB exchange rates feed")
        }
        return ExchangeRates(date: date, perEuro: delegate.rates)
    }

    public static func fetch(session: URLSession = .shared) async throws -> ExchangeRates {
        var request = URLRequest(url: feedURL)
        request.timeoutInterval = 30
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ProviderError.invalidResponse("ECB exchange rates feed")
        }
        return try parse(data)
    }

    /// `<Cube time="2026-12-18"><Cube currency="USD" rate="1.0412"/>…`
    private final class Parser: NSObject, XMLParserDelegate {
        var date: String?
        var rates: [String: Double] = [:]

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            guard element == "Cube" else { return }
            if let time = attributes["time"] { date = time }
            if let currency = attributes["currency"], let rate = attributes["rate"].flatMap(Double.init) { rates[currency] = rate }
        }
    }
}
