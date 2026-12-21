import Foundation

public enum ProviderKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case scaleway
    case aws
    case openai
    case vercel
    case cloudflare
    case railway
    case supabase
    case upstash
    case neon
    case fly
    case azure
    case gcp
    case demo

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .scaleway: "Scaleway"
        case .aws: "Amazon Web Services"
        case .openai: "OpenAI"
        case .vercel: "Vercel"
        case .cloudflare: "Cloudflare"
        case .railway: "Railway"
        case .supabase: "Supabase"
        case .upstash: "Upstash"
        case .neon: "Neon"
        case .fly: "Fly.io"
        case .azure: "Microsoft Azure"
        case .gcp: "Google Cloud"
        case .demo: "Demo data"
        }
    }

    public var shortName: String {
        switch self {
        case .scaleway: "Scaleway"
        case .aws: "AWS"
        case .openai: "OpenAI"
        case .vercel: "Vercel"
        case .cloudflare: "Cloudflare"
        case .railway: "Railway"
        case .supabase: "Supabase"
        case .upstash: "Upstash"
        case .neon: "Neon"
        case .fly: "Fly.io"
        case .azure: "Azure"
        case .gcp: "GCP"
        case .demo: "Demo"
        }
    }

    public var symbol: String {
        switch self {
        case .scaleway: "cloud.fill"
        case .aws: "shippingbox.fill"
        case .openai: "sparkle"
        case .vercel: "arrowtriangle.up.fill"
        case .cloudflare: "bolt.horizontal.fill"
        case .railway: "tram.fill"
        case .supabase: "bolt.fill"
        case .upstash: "arrow.up.forward.circle.fill"
        case .neon: "cylinder.fill"
        case .fly: "paperplane.fill"
        case .azure: "triangle.fill"
        case .gcp: "hexagon.fill"
        case .demo: "sparkles"
        }
    }

    /// Brand-adjacent tint, hex RGB.
    public var tintHex: String {
        switch self {
        case .scaleway: "#4F0599"
        case .aws: "#FF9900"
        case .openai: "#10A37F"
        case .vercel: "#262626"
        case .cloudflare: "#F38020"
        case .railway: "#853BCE"
        case .supabase: "#3ECF8E"
        case .upstash: "#059669"
        case .neon: "#34D59A"
        case .fly: "#24175B"
        case .azure: "#0078D4"
        case .gcp: "#4285F4"
        case .demo: "#14B8A6"
        }
    }

    /// Whether a working implementation exists. Others are listed as coming soon.
    public var isAvailable: Bool {
        switch self {
        case .scaleway, .aws, .openai, .vercel, .cloudflare, .railway, .supabase, .upstash, .neon, .fly, .demo: true
        case .azure, .gcp: false
        }
    }

    public var blurb: String {
        switch self {
        case .scaleway: "Billing API plus inventory, so costs are split by environment and resource."
        case .aws: "Cost Explorer, split by environment tag or account, service, usage type and region."
        case .openai: "Daily costs per project and model, from the organization Costs API."
        case .vercel: "Daily billed charges per project and product (FOCUS)."
        case .cloudflare: "Daily billable usage per zone and product."
        case .railway: "Usage per project, service and environment, priced at list rates."
        case .supabase: "Plan and compute add-ons per project, estimated for the running month."
        case .upstash: "This month’s cost of each Redis database, with recent days."
        case .neon: "Daily usage per Postgres project, priced at list rates. Paid plans only."
        case .fly: "Usage per app and product, for this month and the 3 before."
        case .azure: "Cost Management queries per subscription."
        case .gcp: "BigQuery billing export."
        case .demo: "A realistic fictional company, to try the app without credentials."
        }
    }

    /// Shortest automatic refresh interval. Cost Explorer bills every request
    /// and only updates its data a few times a day, so polling it hourly would
    /// cost money for nothing. Manual refreshes are not limited.
    public var minimumAutoRefreshHours: Int {
        self == .aws ? 6 : 0
    }

    /// How many months before the running one the API reports; nil for no limit.
    /// Older months are not fetched and keep the last report saved during them.
    public var monthsOfHistory: Int? {
        switch self {
        case .upstash, .supabase: 0
        case .fly: 3
        default: nil
        }
    }

    /// Whether keys can come from the provider's own CLI configuration.
    public var supportsCLIProfiles: Bool {
        self == .scaleway || self == .aws
    }

    /// Settings asked for whatever the credential source, including when keys
    /// come from a CLI profile.
    public var options: [CredentialField] {
        self == .aws ? Self.awsOptions : []
    }

    private static let awsOptions = [
        CredentialField(key: AWSProvider.environmentTagKey, label: "Environment tag", placeholder: "Optional, e.g. Environment", isSecret: false,
                        help: "A cost allocation tag whose value names the environment. Without it, environments are read from account names.",
                        isOptional: true),
    ]

    /// The credentials the add-account form asks for when keys are typed in.
    public var fields: [CredentialField] {
        switch self {
        case .scaleway:
            [
                CredentialField(key: "secret_key", label: "Secret key", placeholder: "xxxxxxxx-xxxx-…", isSecret: true,
                                help: "An IAM API key with BillingReadOnly, plus read access to the products you use for per-resource attribution."),
                CredentialField(key: "organization_id", label: "Organization ID", placeholder: "xxxxxxxx-xxxx-…", isSecret: false,
                                help: "Console → Organization settings."),
            ]
        case .aws:
            [
                CredentialField(key: "access_key_id", label: "Access key ID", placeholder: "AKIA…", isSecret: false,
                                help: "An IAM user key allowed ce:GetCostAndUsage. Use the management (payer) account to see every linked account."),
                CredentialField(key: "secret_access_key", label: "Secret access key", placeholder: "", isSecret: true, help: nil),
                CredentialField(key: "session_token", label: "Session token", placeholder: "Only for temporary keys", isSecret: true,
                                help: "Needed with temporary (ASIA…) credentials only.", isOptional: true),
            ]
        case .openai:
            [
                CredentialField(key: "admin_key", label: "Admin key", placeholder: "sk-admin-…", isSecret: true,
                                help: "Organization settings → Admin keys. Project API keys cannot read costs."),
            ]
        case .vercel:
            [
                CredentialField(key: "token", label: "Access token", placeholder: "", isSecret: true,
                                help: "Account settings → Tokens, scoped to the team. Billing data needs a paid team."),
                CredentialField(key: "team_id", label: "Team ID", placeholder: "team_…", isSecret: false,
                                help: "Team settings → General. Leave empty for the token's default team.", isOptional: true),
            ]
        case .cloudflare:
            [
                CredentialField(key: "token", label: "API token", placeholder: "", isSecret: true,
                                help: "A token with Account → Billing → Read."),
                CredentialField(key: "account_id", label: "Account ID", placeholder: "32 hexadecimal characters", isSecret: false,
                                help: "Shown in the dashboard sidebar of any zone."),
                CredentialField(key: CloudflareProvider.plansKey, label: "Monthly plans", placeholder: "Optional, e.g. 5 for Workers Paid",
                                isSecret: false, help: "Subscriptions the usage API leaves out, in USD per month.", isOptional: true),
            ]
        case .railway:
            [
                CredentialField(key: "token", label: "API token", placeholder: "", isSecret: true,
                                help: "railway.com/account/tokens. An account token sees every workspace; a workspace token sees its own."),
                CredentialField(key: "workspace_id", label: "Workspace ID", placeholder: "Only with a workspace token", isSecret: false,
                                help: "Leave empty with an account token.", isOptional: true),
            ]
        case .supabase:
            [
                CredentialField(key: "token", label: "Access token", placeholder: "sbp_…", isSecret: true,
                                help: "supabase.com/dashboard/account/tokens."),
                CredentialField(key: "organization", label: "Organization slug", placeholder: "Optional", isSecret: false,
                                help: "Leave empty to include every organization the token sees.", isOptional: true),
            ]
        case .upstash:
            [
                CredentialField(key: "email", label: "Email", placeholder: "you@example.com", isSecret: false,
                                help: "The email of the Upstash account."),
                CredentialField(key: "api_key", label: "API key", placeholder: "", isSecret: true,
                                help: "Console → Account → Management API. A read-only key is enough."),
            ]
        case .neon:
            [
                CredentialField(key: "api_key", label: "API key", placeholder: "napi_…", isSecret: true,
                                help: "Account settings → API keys, or an organization API key."),
                CredentialField(key: "org_id", label: "Organization ID", placeholder: "Optional, org-…", isSecret: false,
                                help: "Organization settings → General. Needed with an organization key; otherwise leave empty to read every paid organization.",
                                isOptional: true),
            ]
        case .fly:
            [
                CredentialField(key: "token", label: "Access token", placeholder: "FlyV1 fm2_…", isSecret: true,
                                help: "From fly tokens create readonly, or fly tokens create org if it can’t read billing. Tokens from fly auth token (fo1_…) are refused."),
                CredentialField(key: "organization", label: "Organization", placeholder: "personal", isSecret: false,
                                help: "The organization slug from fly orgs list. Leave empty for your personal organization.", isOptional: true),
            ]
        case .azure:
            [
                CredentialField(key: "tenant_id", label: "Tenant ID", placeholder: "", isSecret: false, help: nil),
                CredentialField(key: "client_id", label: "Client ID", placeholder: "", isSecret: false, help: nil),
                CredentialField(key: "client_secret", label: "Client secret", placeholder: "", isSecret: true, help: nil),
                CredentialField(key: "subscription_id", label: "Subscription ID", placeholder: "", isSecret: false, help: nil),
            ]
        case .gcp:
            [
                CredentialField(key: "service_account_json", label: "Service account JSON", placeholder: "", isSecret: true, help: nil),
                CredentialField(key: "billing_table", label: "Billing export table", placeholder: "project.dataset.table", isSecret: false, help: nil),
            ]
        case .demo:
            []
        }
    }
}

public struct CredentialField: Sendable, Hashable, Identifiable {
    public var id: String { key }
    public var key: String
    public var label: String
    public var placeholder: String
    public var isSecret: Bool
    public var help: String?
    /// The form can be submitted with this left empty.
    public var isOptional: Bool

    public init(key: String, label: String, placeholder: String, isSecret: Bool, help: String?, isOptional: Bool = false) {
        self.key = key
        self.label = label
        self.placeholder = placeholder
        self.isSecret = isSecret
        self.help = help
        self.isOptional = isOptional
    }
}
