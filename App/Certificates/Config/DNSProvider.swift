import Foundation

/// A DNS provider lego can add Let's Encrypt's TXT record with, so a certificate can be checked
/// through DNS: needed for wildcard names (*.example.com), and for servers port 80 doesn't reach.
/// The variables are lego's (`lego dnshelp -c <id>`). Secrets are kept in files only lego's
/// account can read and passed as `<VARIABLE>_FILE`, so they're never in a script or a command.
struct DNSProvider: Identifiable, Sendable {
    struct Field: Sendable {
        var variable: String
        var label: String
        var secret = true
        var placeholder = ""
    }

    let id: String
    let name: String
    let fields: [Field]
    /// Where to make the credentials.
    let help: String

    /// Route 53's keys can't be passed as files: they go in an AWS credentials file instead.
    var usesAWSCredentialsFile: Bool { id == "route53" }

    static let all: [DNSProvider] = [
        DNSProvider(id: "cloudflare", name: "Cloudflare",
                    fields: [Field(variable: "CF_DNS_API_TOKEN", label: "API token")],
                    help: "In Cloudflare, My Profile › API Tokens › Create Token, using the Edit zone DNS template for your domain."),
        DNSProvider(id: "route53", name: "Amazon Route 53",
                    fields: [Field(variable: "AWS_ACCESS_KEY_ID", label: "Access key ID"),
                             Field(variable: "AWS_SECRET_ACCESS_KEY", label: "Secret access key"),
                             Field(variable: "AWS_REGION", label: "Region", secret: false, placeholder: "us-east-1")],
                    help: "An IAM user's access key, allowed route53:GetChange, ListHostedZonesByName, ListResourceRecordSets and ChangeResourceRecordSets."),
        DNSProvider(id: "digitalocean", name: "DigitalOcean",
                    fields: [Field(variable: "DO_AUTH_TOKEN", label: "API token")],
                    help: "In DigitalOcean, API › Generate New Token, with write access."),
        DNSProvider(id: "gandiv5", name: "Gandi",
                    fields: [Field(variable: "GANDIV5_PERSONAL_ACCESS_TOKEN", label: "Personal access token")],
                    help: "In Gandi, User Settings › Authentication options › Personal Access Token, allowed to manage DNS records."),
        DNSProvider(id: "godaddy", name: "GoDaddy",
                    fields: [Field(variable: "GODADDY_API_KEY", label: "API key"), Field(variable: "GODADDY_API_SECRET", label: "API secret")],
                    help: "A production key from developer.godaddy.com/keys. GoDaddy only allows its API for some accounts."),
        DNSProvider(id: "hetzner", name: "Hetzner",
                    fields: [Field(variable: "HETZNER_API_TOKEN", label: "API token")],
                    help: "In Hetzner's Console, your project › Security › API tokens, with read and write access."),
        DNSProvider(id: "linode", name: "Linode (Akamai)",
                    fields: [Field(variable: "LINODE_TOKEN", label: "API token")],
                    help: "In Linode's Cloud Manager, API Tokens › Create a Personal Access Token, with Domains read/write."),
        DNSProvider(id: "namecheap", name: "Namecheap",
                    fields: [Field(variable: "NAMECHEAP_API_USER", label: "API user", secret: false, placeholder: "your Namecheap user name"),
                             Field(variable: "NAMECHEAP_API_KEY", label: "API key")],
                    help: "In Namecheap, Profile › Tools › API Access. Add this Mac's public IP address to the allowed list."),
        DNSProvider(id: "ovh", name: "OVHcloud",
                    fields: [Field(variable: "OVH_ENDPOINT", label: "Endpoint", secret: false, placeholder: "ovh-eu"),
                             Field(variable: "OVH_APPLICATION_KEY", label: "Application key"),
                             Field(variable: "OVH_APPLICATION_SECRET", label: "Application secret"),
                             Field(variable: "OVH_CONSUMER_KEY", label: "Consumer key")],
                    help: "Create keys at your region's createToken page (such as eu.api.ovh.com/createToken), allowed GET, POST and DELETE on /domain/zone/*."),
        DNSProvider(id: "porkbun", name: "Porkbun",
                    fields: [Field(variable: "PORKBUN_API_KEY", label: "API key"), Field(variable: "PORKBUN_SECRET_API_KEY", label: "Secret API key")],
                    help: "In Porkbun, Account › API Access, then turn on API access for the domain."),
        DNSProvider(id: "desec", name: "deSEC",
                    fields: [Field(variable: "DESEC_TOKEN", label: "Token")],
                    help: "In deSEC, Token Management › create a token."),
        DNSProvider(id: "dnsimple", name: "DNSimple",
                    fields: [Field(variable: "DNSIMPLE_OAUTH_TOKEN", label: "API access token")],
                    help: "In DNSimple, Account › Access Tokens."),
    ]

    static func named(_ id: String?) -> DNSProvider? { all.first { $0.id == id } }

    /// A setting that isn't secret (a region, endpoint or user name): it goes in the script.
    static func validate(setting value: String, label: String) throws {
        guard value.range(of: #"^[A-Za-z0-9._:/@-]{1,253}$"#, options: .regularExpression) != nil else {
            throw MacServError("Enter the \(label) (letters, numbers and . _ : / @ - only).")
        }
    }

    static func validate(secret value: String, label: String) throws {
        guard !value.isEmpty, value.count <= 4096, !value.contains(where: { $0.isNewline || $0 == "\0" }) else {
            throw MacServError("Enter the \(label) (on one line).")
        }
    }

    /// Checks a full set of values: every field filled in and safe.
    func validate(settings: [String: String], secrets: [String: String]) throws {
        for field in fields {
            if field.secret {
                try Self.validate(secret: secrets[field.variable] ?? "", label: field.label)
            } else {
                try Self.validate(setting: settings[field.variable] ?? "", label: field.label)
            }
        }
    }

    /// The secrets' files: one per variable, or Route 53's one AWS credentials file.
    func secretFiles(_ secrets: [String: String]) -> [(name: String, contents: String)] {
        if usesAWSCredentialsFile {
            return [("aws-credentials", "[default]\naws_access_key_id = \(secrets["AWS_ACCESS_KEY_ID"] ?? "")\naws_secret_access_key = \(secrets["AWS_SECRET_ACCESS_KEY"] ?? "")\n")]
        }
        return fields.filter(\.secret).map { ($0.variable, secrets[$0.variable] ?? "") }
    }

    /// What lego's command gets: settings as values, secrets as the paths of their files.
    func environment(settings: [String: String], folder: String) -> [String] {
        var variables = fields.filter { !$0.secret }.map { "\($0.variable)=\(settings[$0.variable] ?? "")" }
        if usesAWSCredentialsFile {
            variables.append("AWS_SHARED_CREDENTIALS_FILE=\(folder)/aws-credentials")
        } else {
            variables += fields.filter(\.secret).map { "\($0.variable)_FILE=\(folder)/\($0.variable)" }
        }
        return variables
    }
}
