#if !SYSTEM_SERVICES
import Foundation

/// What a website does beyond serving files, kept apart from the website itself: its access log, compression, CORS and caching.
struct SiteOptions: Codable, Equatable, Sendable {
    enum Cache: String, Codable, CaseIterable, Sendable, Identifiable {
        case normal, never, day
        var id: Self { self }
        var title: String {
            switch self {
            case .normal: "Leave to the browser"
            case .never: "Never cache (for development)"
            case .day: "Cache for a day"
            }
        }
    }

    /// Writes each request to a log file you can read in the website's Logs.
    var accessLog = false
    /// Squeezes responses (gzip, zstd) when the browser asks for it. Cheap and nearly always wanted.
    var compress = true
    /// Lets web pages from other addresses read this website (and answers their preflight checks).
    var cors = false
    var cache = Cache.normal

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SiteOptions()
        accessLog = try c.decodeIfPresent(Bool.self, forKey: .accessLog) ?? d.accessLog
        compress = try c.decodeIfPresent(Bool.self, forKey: .compress) ?? d.compress
        cors = try c.decodeIfPresent(Bool.self, forKey: .cors) ?? d.cors
        cache = try c.decodeIfPresent(Cache.self, forKey: .cache) ?? d.cache
    }

    private enum CodingKeys: String, CodingKey { case accessLog, compress, cors, cache }
}
#endif
