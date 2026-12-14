#if SYSTEM_SERVICES
import Foundation

/// Containers › Settings › Docker-compatible API: socktainer as a launch agent.
extension ContainerStore {
    private var home: String { FileManager.default.homeDirectoryForCurrentUser.path }

    /// Its launch agent is installed (MacServ turned it on).
    var dockerAPIIsOn: Bool { FileManager.default.fileExists(atPath: DockerAPI.agentPath(home: home)) }

    /// Answers on its socket.
    func dockerAPIAnswers() async -> Bool {
        let result = try? await ProcessRunner.run("/usr/bin/curl", ["-s", "--max-time", "3", "--unix-socket", DockerAPI.socketPath(home: home), "http://localhost/_ping"],
                                                  timeout: .seconds(6))
        return result?.stdout == "OK"
    }

    /// The docker command, if Homebrew (or Docker Desktop) installed one.
    func dockerCommand(homebrewPrefix: String?) -> String? {
        [homebrewPrefix.map { $0 + "/bin/docker" }, "/usr/local/bin/docker"].compactMap { $0 }
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func setDockerAPI(_ on: Bool) async throws {
        let path = DockerAPI.agentPath(home: home)
        if on {
            guard let prefix = homebrew.prefix else { throw MacServError("Homebrew isn't installed.") }
            let socktainer = prefix + "/opt/socktainer/bin/socktainer"
            if !FileManager.default.isExecutableFile(atPath: socktainer) { try await homebrew.install([DockerAPI.formula]) }
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: (DockerAPI.logPath(home: home) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: DockerAPI.agent(socktainer: socktainer, home: home), format: .xml, options: 0)
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            _ = try? await ProcessRunner.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(DockerAPI.label)"], timeout: .seconds(15))
            let loaded = try await ProcessRunner.run("/bin/launchctl", ["bootstrap", "gui/\(getuid())", path], timeout: .seconds(15))
            guard loaded.exitCode == 0 else {
                throw MacServError("macOS didn't start socktainer: \(loaded.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            for _ in 0..<20 {
                if await dockerAPIAnswers() { break }
                try await Task.sleep(for: .milliseconds(500))
            }
            guard await dockerAPIAnswers() else {
                throw MacServError("socktainer started but isn't answering yet. Its log is in ~/Library/Logs/MacServ/socktainer.log.")
            }
            activity.add("Containers", "Turned on the Docker-compatible API (socktainer).")
        } else {
            await AppsStore.removeLaunchAgent(DockerAPI.label, path: path)
            activity.add("Containers", "Turned off the Docker-compatible API.")
        }
    }
}
#endif
