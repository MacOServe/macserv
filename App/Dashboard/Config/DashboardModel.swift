#if DASHBOARD
import Foundation

/// The web dashboard: a page of tiles linking to this Mac's apps and websites, with the server's
/// status. It only shows things; nothing on it changes the server.
///
/// Two files feed the page. MacServ writes `macserv.json` (the tiles, services and alerts) when
/// they change. A launchd job, running as its own hidden account, writes `live/status.json`
/// every minute (uptime, load, memory, disk, and whether each service and app answers), so the
/// page stays current when MacServ isn't open.
struct DashboardSettings: Codable, Equatable, Sendable {
    /// The dashboard's website; nil while the dashboard is off.
    var websiteID: UUID?
    var domain = ""
    var port = 80
    /// Shown at the top of the page; empty uses the Mac's name.
    var title = ""

    var isOn: Bool { websiteID != nil }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = DashboardSettings()
        websiteID = try c.decodeIfPresent(UUID.self, forKey: .websiteID)
        domain = try c.decodeIfPresent(String.self, forKey: .domain) ?? d.domain
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? d.port
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? d.title
    }

    static func validate(domain: String, port: Int) throws {
        guard WebSite.isHostName(domain) else {
            throw MacServError("“\(domain)” isn't a valid address. Use a name such as \(DashboardPaths.suggestedDomain(macName: "server")).")
        }
        guard (1...65535).contains(port) else { throw MacServError("The port must be between 1 and 65535.") }
    }

    static func validate(title: String) throws {
        guard title.count <= 60, !title.contains(where: \.isNewline) else {
            throw MacServError("The dashboard's title must be one line of up to 60 characters.")
        }
    }
}

enum DashboardPaths {
    static let directory = MSConstants.rootDataDirectory + "/dashboard"
    /// The website's folder: root's, readable by everyone (Apache serves it).
    static let site = directory + "/www"
    /// The status job's folder inside it, the only place its account can write.
    static let live = site + "/live"
    static let page = site + "/index.html"
    static let pageScript = site + "/dashboard.js"
    static let content = site + "/macserv.json"
    static let status = live + "/status.json"
    static let script = directory + "/status.sh"

    static let jobLabel = MSConstants.managedLabelPrefix + "dashboard"
    /// The status job's hidden account.
    static let accountName = SiteAccounts.name(for: UUID(uuidString: "D4A5B0A2-7C3E-4F18-9B6D-2E1F0C8A7D53")!)
    /// How often the status job runs.
    static let interval = 60

    /// "studio-mac.local" for a Mac called "Studio Mac": its Bonjour name, which every device on
    /// the network can find without DNS.
    static func suggestedDomain(macName: String) -> String {
        let cleaned = macName.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let name = String(cleaned).split(separator: "-").joined(separator: "-")
        return (name.isEmpty ? "this-mac" : name) + ".local"
    }

    /// "studio-mac.local" for a Mac whose Bonjour name (System Settings › General › Sharing ›
    /// Local hostname) is "Studio-Mac". That name is what other devices actually find: it can
    /// differ from the computer name, for instance "Studio-Mac-2" when another device on the
    /// network already has "Studio-Mac".
    static func bonjourDomain(localHostName: String) -> String? {
        let name = localHostName.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n"))
        return name.isEmpty ? nil : name + ".local"
    }

    /// The Bonjour address when it's known, otherwise one made from the computer name.
    static func suggestedDomain(macName: String, localHostName: String?) -> String {
        localHostName.flatMap(bonjourDomain(localHostName:)) ?? suggestedDomain(macName: macName)
    }

    /// For an address ending in .local that isn't this Mac's Bonjour name, the name that would work.
    /// Nothing answers for such an address, so browsers just hang. Nil when it's fine, or when it
    /// isn't a .local address (those come from the person's own DNS or hosts file).
    static func bonjourCorrection(for domain: String, localHostName: String?) -> String? {
        let domain = domain.lowercased().trimmingCharacters(in: .whitespaces)
        guard domain.hasSuffix(".local"), let right = localHostName.flatMap(bonjourDomain(localHostName:)),
              domain != right else { return nil }
        return right
    }
}

/// What MacServ writes for the page (`macserv.json`).
struct DashboardContent: Codable, Equatable, Sendable {
    struct Tile: Codable, Equatable, Sendable {
        enum Group: String, Codable, Sendable { case apps = "Apps", websites = "Websites" }
        /// Also the key for its state in status.json.
        var id: String
        var name: String
        var url: String
        var group: Group
        /// What it is, such as "Container" or "Website".
        var kind: String
        /// An index into the page's tile colours, fixed per app so tiles keep their colour.
        var colour: Int
    }

    struct Service: Codable, Equatable, Sendable {
        var id: String
        var name: String
    }

    struct Alert: Codable, Equatable, Sendable {
        /// "info", "warning" or "critical".
        var level: String
        var title: String
        var message: String
    }

    var title: String
    var tiles: [Tile] = []
    var services: [Service] = []
    var alerts: [Alert] = []
    /// Packages with updates waiting.
    var updates = 0
    /// When MacServ last looked (the alerts are only as fresh as this).
    var updated = ""

    /// The page's tile colours (white text passes WCAG AA on each).
    static let colourCount = 8

    /// A colour that stays the same for an app however many tiles there are.
    static func colour(for key: String) -> Int {
        // FNV-1a: stable across launches, unlike Hasher.
        var hash: UInt32 = 2_166_136_261
        for byte in key.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return Int(hash % UInt32(colourCount))
    }

    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// What the status job checks: launchd jobs per service, and a page per tile.
struct DashboardChecks: Equatable, Sendable {
    struct Service: Equatable, Sendable {
        var id: String
        var labels: [String]
    }

    /// A page asked for as a visitor would: by name (so Apache picks the right website, and
    /// HTTPS gets the right certificate) but connecting to this Mac, on the address the website
    /// listens on. HTTPS websites are asked over HTTPS, so a redirect to HTTPS isn't taken for
    /// the site answering. The certificate isn't checked: this is only whether it answers.
    struct Page: Equatable, Sendable {
        /// The tile's id.
        var id: String
        var https = false
        /// The name asked for, such as cloud.example.com.
        var host: String
        /// Connected to: 127.0.0.1, or the address a website is bound to.
        var address = "127.0.0.1"
        var port: Int
        var path = "/"

        /// For a website: over HTTPS if it has it, on its own address if it has one.
        static func site(id: String, _ site: WebSite, path: String = "/", host: String? = nil) -> Page {
            let bound = !site.address.isEmpty && !["0.0.0.0", "::"].contains(site.address)
            return Page(id: id, https: site.https, host: host ?? site.domainName, address: bound ? site.address : "127.0.0.1",
                        port: site.https ? site.httpsPort : site.port, path: path.hasPrefix("/") ? path : "/" + path)
        }

        /// curl's --resolve value: name, port and address (IPv6 in brackets).
        var resolve: String { "\(host):\(port):\(address.contains(":") ? "[\(address)]" : address)" }
        var url: String { "\(https ? "https" : "http")://\(host):\(port)\(path)" }
    }

    var services: [Service] = []
    var pages: [Page] = []

    /// Throws unless every value is safe to put in the script.
    func validate() throws {
        let id = #"^[A-Za-z0-9._-]{1,64}$"#
        for service in services {
            guard service.id.range(of: id, options: .regularExpression) != nil else { throw MacServError("“\(service.id)” isn't a valid service id.") }
            for label in service.labels { try DaemonSpec.validate(label: label) }
        }
        for page in pages {
            guard page.id.range(of: id, options: .regularExpression) != nil else { throw MacServError("“\(page.id)” isn't a valid tile id.") }
            guard WebSite.isHostName(page.host) else { throw MacServError("“\(page.host)” isn't a valid host name.") }
            guard ApacheSettings.isIPAddress(page.address) else { throw MacServError("“\(page.address)” isn't an IP address.") }
            guard (1...65_535).contains(page.port) else { throw MacServError("\(page.port) isn't a port.") }
            guard page.path.range(of: #"^/[A-Za-z0-9._~/?=&%-]*$"#, options: .regularExpression) != nil else {
                throw MacServError("“\(page.path)” isn't a path MacServ can check.")
            }
        }
    }
}

enum DashboardRenderer {
    /// The status job's script. Every value in it has been validated, and is single-quoted too.
    static func statusScript(_ checks: DashboardChecks) throws -> String {
        try checks.validate()
        func q(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'" }

        var serviceLines: [String] = []
        for service in checks.services {
            serviceLines.append("service \(q(service.id)) \(service.labels.map(q).joined(separator: " "))")
        }
        var pageLines: [String] = []
        for page in checks.pages {
            pageLines.append("page \(q(page.id)) \(q(page.url)) \(q(page.resolve)) &")
        }

        return """
        #!/bin/sh
        # Written by MacServ: the web dashboard's status, every \(DashboardPaths.interval) seconds.
        # Runs as \(DashboardPaths.accountName), which may write only to \(DashboardPaths.live).
        # Only reads: launchd's job states, sysctl, vm_stat and df, and asks each app's page on this Mac.
        set -u
        PATH=/usr/bin:/bin:/usr/sbin:/sbin
        out=\(q(DashboardPaths.status))
        work=$(mktemp -d) || exit 1
        trap 'rm -rf "$work"' EXIT

        # A service is "running" if all its jobs are, "partly" if some are, otherwise "stopped".
        service() {
            id=$1; shift
            up=0; total=0
            for label in "$@"; do
                total=$((total + 1))
                state=$(launchctl print "system/$label" 2>/dev/null | awk '$1 == "state" && $2 == "=" { print $3; exit }')
                [ "$state" = running ] && up=$((up + 1))
            done
            if [ "$up" -eq "$total" ]; then s=running; elif [ "$up" -gt 0 ]; then s=partly; else s=stopped; fi
            printf '"%s":"%s",' "$id" "$s" >> "$work/services"
        }

        # A page is "up" if it answers with anything but a server error. It's asked for by name,
        # connecting to this Mac (--resolve); HTTPS certificates aren't checked (-k).
        page() {
            code=$(curl -s -k -o /dev/null -w '%{http_code}' --max-time 5 --resolve "$3" "$2" 2>/dev/null)
            case $code in
                2??|3??|4??) s=up ;;
                *) s=down ;;
            esac
            printf '"%s":"%s",\\n' "$1" "$s" >> "$work/pages"
        }

        : > "$work/services"
        : > "$work/pages"
        \(serviceLines.joined(separator: "\n"))
        \(pageLines.joined(separator: "\n"))
        wait

        # "{ sec = 1765432100, usec = 123456 } …": the seconds, not the microseconds.
        boot=$(sysctl -n kern.boottime | sed -n 's/^{ sec = \\([0-9]*\\),.*/\\1/p')
        load=$(sysctl -n vm.loadavg | awk '{ print $2 "," $3 "," $4 }')
        cpus=$(sysctl -n hw.ncpu)
        total=$(sysctl -n hw.memsize)
        # In use, as Activity Monitor counts it: app memory, wired and compressed.
        used=$(vm_stat | awk -v size="$(sysctl -n hw.pagesize)" '
            /^Anonymous pages/ { a = $3 } /^Pages purgeable/ { p = $3 }
            /^Pages wired down/ { w = $4 } /^Pages occupied by compressor/ { c = $5 }
            END { printf "%.0f", (a - p + w + c) * size }')
        disk=$(df -k /System/Volumes/Data | awk 'NR == 2 { printf "%.0f,%.0f", $2 * 1024, $4 * 1024 }')
        [ -n "$disk" ] || disk=0,0

        services=$(tr -d '\\n' < "$work/services" | sed 's/,$//')
        pages=$(tr -d '\\n' < "$work/pages" | sed 's/,$//')
        printf '{"time":%s,"boot":%s,"load":[%s],"cpus":%s,"memory":{"total":%s,"used":%s},"disk":{"total":%s,"free":%s},"services":{%s},"tiles":{%s}}\\n' \\
            "$(date +%s)" "${boot:-0}" "${load:-0,0,0}" "${cpus:-1}" "${total:-0}" "${used:-0}" \\
            "${disk%%,*}" "${disk##*,}" "$services" "$pages" > "$work/status.json"
        # Replaced in one step, so the page never reads half a file.
        cp "$work/status.json" "$out.new" && chmod 644 "$out.new" && mv -f "$out.new" "$out"

        """
    }

    /// The page itself: static, reading the two JSON files. No outside resources.
    static func page() -> String { dashboardPage }
    static func script() -> String { dashboardScript }
}
#endif
