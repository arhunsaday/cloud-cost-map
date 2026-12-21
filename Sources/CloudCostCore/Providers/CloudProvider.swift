import Foundation

/// The one thing a cloud has to implement to appear in the app: turn billing
/// periods into `CostReport`s. Everything else (charts, insights, export,
/// budgets, menu bar) works from the reports.
public protocol CloudProvider: Sendable {
    /// Cheap call that proves the credentials work. Throws a readable error otherwise.
    func validate() async throws

    /// One report per requested period it can report on. Providers should
    /// fetch shared data (inventory, project names) once for all periods.
    /// Those whose API only knows the running month return that one alone
    /// (`ProviderKind.monthsOfHistory` says how far back each one goes).
    func fetchReports(for periods: [BillingPeriod], progress: @escaping @Sendable (String) -> Void) async throws -> [CostReport]
}

/// Options that apply to every provider.
public struct FetchOptions: Sendable {
    public var environments: EnvironmentClassifier
    public var pricing: ProviderPricing

    public init(environments: EnvironmentClassifier = .default, pricing: ProviderPricing = .default) {
        self.environments = environments
        self.pricing = pricing
    }
}

public enum ProviderError: LocalizedError, Sendable {
    case missingCredential(String)
    case http(status: Int, message: String)
    case notImplemented(ProviderKind)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .missingCredential(let field): "Missing \(field)."
        case .http(let status, let message):
            switch status {
            case 401: "The API rejected the key (401). Check that it is valid and not expired."
            case 403: "The key is valid but lacks billing permission (403). \(message)"
            default: "The API answered \(status). \(message)"
            }
        case .notImplemented(let kind): "\(kind.displayName) is not supported yet."
        case .invalidResponse(let what): "Unexpected response: \(what)."
        }
    }
}

/// Builds the provider for an account, resolving its credentials.
public enum ProviderFactory {
    public static func make(for account: Account, credentials: CredentialStore, options: FetchOptions) throws -> CloudProvider {
        switch account.provider {
        case .demo:
            return DemoProvider(account: account)
        case .scaleway:
            let config = try ScalewayProvider.Configuration.resolve(account: account, credentials: credentials)
            return ScalewayProvider(account: account, configuration: config, options: options)
        case .aws:
            let config = try AWSProvider.Configuration.resolve(account: account, credentials: credentials)
            return AWSProvider(account: account, configuration: config, options: options)
        case .openai:
            return try OpenAIProvider(account: account, credentials: credentials, options: options)
        case .vercel:
            return try VercelProvider(account: account, credentials: credentials, options: options)
        case .cloudflare:
            return try CloudflareProvider(account: account, credentials: credentials, options: options)
        case .railway:
            return try RailwayProvider(account: account, credentials: credentials, options: options)
        case .supabase:
            return try SupabaseProvider(account: account, credentials: credentials, options: options)
        case .upstash:
            return try UpstashProvider(account: account, credentials: credentials, options: options)
        case .neon:
            return try NeonProvider(account: account, credentials: credentials, options: options)
        case .fly:
            return try FlyProvider(account: account, credentials: credentials)
        case .azure, .gcp:
            throw ProviderError.notImplemented(account.provider)
        }
    }
}

extension CredentialStore {
    /// A secret the account cannot work without.
    func required(_ key: String, _ label: String, for account: Account) throws -> String {
        guard let value = secret(key, for: account.id)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            throw ProviderError.missingCredential(label)
        }
        return value
    }
}

extension Account {
    /// A non-empty setting, trimmed.
    func setting(_ key: String) -> String? {
        let value = settings[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }
}
