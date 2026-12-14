import Foundation

enum PostgresConfigQuote {
    /// A value in postgresql.conf: in single quotes, with a quote or backslash inside doubled.
    static func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "''") + "'"
    }
}
