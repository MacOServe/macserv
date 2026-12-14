#if SYSTEM_SERVICES
import Foundation

/// Copying a volume's files out to a tar file and back, for export and import. `container` has
/// no command for it, so a small throwaway container mounts the volume and runs tar. Apps using
/// the volume are stopped while it's copied, so the copy is consistent, then started again.
extension ContainerStore {
    /// A small image with tar, used only for these copies.
    static let copyImage = "docker.io/library/alpine:3"

    /// Writes the volume's files to `<folder>/<volume>.tar`.
    func archiveVolume(_ name: String, into folder: String) async throws {
        try ContainerVolume.validate(name: name)
        try await withUsersStopped(of: name) {
            try await self.run(["run", "--rm",
                                "--mount", "type=volume,source=\(name),target=/data,readonly",
                                "--mount", "type=bind,source=\(folder),target=/out",
                                Self.copyImage, "tar", "-cf", "/out/\(name).tar", "-C", "/data", "."], timeout: .seconds(6 * 3600))
        }
    }

    /// Makes the volume (labelled for its container, as MacServ's own are) and fills it from
    /// `<folder>/<volume>.tar`. Refuses if it already exists, so nothing is overwritten.
    func restoreVolume(_ name: String, containerID: UUID?, from folder: String) async throws {
        try ContainerVolume.validate(name: name)
        if !systemRunning { await startSystem() }
        await refresh()
        guard !volumes.contains(where: { $0.name == name }) else {
            throw MacServError("A volume called \(name) already exists, so it was left as it is.")
        }
        var create = ["volume", "create"]
        if let containerID { create += ["--label", "\(ManagedContainer.label)=\(containerID.uuidString)"] }
        try await run(create + [name])
        try await run(["run", "--rm",
                       "--mount", "type=volume,source=\(name),target=/data",
                       "--mount", "type=bind,source=\(folder),target=/in,readonly",
                       Self.copyImage, "tar", "-xpf", "/in/\(name).tar", "-C", "/data"], timeout: .seconds(6 * 3600))
        await refresh()
    }

    private func withUsersStopped(of volume: String, _ body: () async throws -> Void) async throws {
        if !systemRunning { await startSystem() }
        await refresh()
        let running = containers.filter { $0.volumeNames.contains(volume) && state(of: $0)?.isRunning == true }
        for container in running {
            if let error = await stop(container) { throw MacServError(error) }
        }
        do {
            try await body()
        } catch {
            for container in running { _ = await start(container) }
            throw error
        }
        for container in running { _ = await start(container) }
    }
}
#endif
