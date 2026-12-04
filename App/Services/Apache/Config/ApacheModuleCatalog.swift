import Foundation

/// The Apache modules Homebrew's httpd provides, in a safe load order, with short descriptions.
enum ApacheModuleCatalog {
    /// Module names (as in mod_<name>.so) found in the modules folder, excluding processing models.
    static func available(inDirectory directory: String) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
        return files.compactMap { file -> String? in
            guard file.hasPrefix("mod_"), file.hasSuffix(".so") else { return nil }
            let name = String(file.dropFirst(4).dropLast(3))
            return name.hasPrefix("mpm_") ? nil : name
        }
        .sorted()
    }

    /// The order modules appear in an httpd.conf (commented out or not).
    static func loadOrder(fromConfig text: String) -> [String] {
        let pattern = #"^\s*#?\s*LoadModule\s+\S+\s+\S*mod_([a-z0-9_]+)\.so"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .anchorsMatchLines) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
        .filter { !$0.hasPrefix("mpm_") }
    }

    static func summary(for name: String) -> String {
        summaries[name] ?? ""
    }

    private static let summaries: [String: String] = [
        "access_compat": "Older Allow/Deny access rules (Apache 2.2 style)",
        "actions": "Run CGI scripts for particular file types or methods",
        "alias": "Alias and Redirect: map URLs to folders and redirect requests",
        "auth_basic": "Basic (username and password) authentication",
        "auth_digest": "Digest authentication",
        "auth_form": "Login-form authentication",
        "authn_core": "Core authentication support",
        "authn_dbm": "Users stored in DBM files",
        "authn_file": "Users stored in password files (htpasswd)",
        "authz_core": "Core access control (required)",
        "authz_groupfile": "Groups stored in plain text files",
        "authz_host": "Allow or deny by IP address or host name",
        "authz_owner": "Allow access based on file ownership",
        "authz_user": "Allow or deny particular users",
        "autoindex": "Folder listings",
        "brotli": "Brotli compression",
        "cache": "HTTP caching",
        "cache_disk": "Cache stored on disk",
        "cache_socache": "Cache stored in shared memory",
        "cgi": "CGI scripts (Prefork only)",
        "cgid": "CGI scripts (Event and Worker)",
        "dav": "WebDAV",
        "dav_fs": "WebDAV storage in folders",
        "dav_lock": "WebDAV locking",
        "deflate": "Gzip compression of responses",
        "dir": "Index files (index.html) and trailing-slash redirects",
        "env": "Pass environment variables to scripts",
        "expires": "Expires and Cache-Control headers",
        "filter": "Output filters",
        "headers": "Change request and response headers",
        "http2": "HTTP/2",
        "include": "Server-side includes (SSI)",
        "info": "Server configuration page (/server-info)",
        "log_config": "Access logs",
        "logio": "Log bytes sent and received",
        "macro": "Configuration macros",
        "mime": "File types by extension (required for most sites)",
        "mime_magic": "File types by content",
        "negotiation": "Content negotiation (language and format variants)",
        "proxy": "Proxy and reverse proxy",
        "proxy_balancer": "Load balancing across back-end servers",
        "proxy_fcgi": "FastCGI back ends, such as PHP-FPM",
        "proxy_http": "HTTP back ends",
        "proxy_wstunnel": "WebSocket back ends",
        "ratelimit": "Limit bandwidth per client",
        "remoteip": "Use the client address from a proxy header",
        "reqtimeout": "Timeouts for slow clients",
        "rewrite": "URL rewriting (used by most PHP applications)",
        "session": "Sessions",
        "setenvif": "Set variables based on the request",
        "slotmem_shm": "Shared memory (needed by some other modules)",
        "socache_shmcb": "Shared-memory cache (needed for HTTPS sessions)",
        "speling": "Correct mistyped URLs",
        "ssl": "HTTPS (SSL/TLS)",
        "status": "Server status page (/server-status)",
        "substitute": "Search and replace in responses",
        "unique_id": "A unique ID for each request",
        "unixd": "Run as the _www user (required)",
        "userdir": "Users' personal websites (~user)",
        "version": "Configuration that depends on the Apache version",
        "vhost_alias": "Websites by folder name (mass virtual hosting)",
    ]
}
