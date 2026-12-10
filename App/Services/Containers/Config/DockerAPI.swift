import Foundation

/// Docker's API on top of Apple's `container`, from socktainer (Homebrew), so the `docker` and
/// `docker compose` commands and tools made for Docker work on this Mac. It runs as you (a
/// launch agent), like Apple's container services, with its socket in ~/.socktainer, which only
/// you can open. Anything that can use the socket can do what you can with containers.
enum DockerAPI {
    static let formula = "socktainer"
    static let label = "com.macserv.socktainer"
    /// The Docker context socktainer creates, so `docker context use socktainer` points the
    /// docker command at it.
    static let contextName = "socktainer"

    static func agentPath(home: String) -> String { home + "/Library/LaunchAgents/\(label).plist" }
    static func socketPath(home: String) -> String { home + "/.socktainer/container.sock" }
    static func logPath(home: String) -> String { home + "/Library/Logs/MacServ/socktainer.log" }

    /// The launch agent: always running while you're logged in. Volumes made through it write
    /// through to disk (fsync), which a server's data needs, rather than socktainer's faster
    /// default.
    static func agent(socktainer: String, home: String) -> [String: Any] {
        [
            "Label": label,
            "ProgramArguments": [socktainer, "--volume-sync", "fsync"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ProcessType": "Background",
            "StandardOutPath": logPath(home: home),
            "StandardErrorPath": logPath(home: home),
        ]
    }
}
