#if SYSTEM_SERVICES
import Foundation
import Observation

/// Backup jobs. Each one runs as a scheduled task, so TaskStore installs, runs and logs it;
/// this keeps the settings the task's script is made from.
@MainActor @Observable
final class BackupsStore {
    private static let settingsName = "backups"

    private(set) var jobs: [BackupJob]
    private(set) var lastError: String?

    private let tasks: TaskStore

    init(tasks: TaskStore) {
        self.tasks = tasks
        jobs = SettingsFile.load([BackupJob].self, name: Self.settingsName) ?? []
    }

    /// The scheduled task behind a job, as installed (nil if it isn't).
    func task(for job: BackupJob) -> ScheduledTask? { tasks.tasks.first { $0.id == job.id } }

    func save(_ job: BackupJob) async -> Bool {
        lastError = nil
        do { try job.validate() } catch { lastError = error.localizedDescription; return false }
        // Archives are found by name: two backups making the same names in one folder would
        // delete each other's.
        if job.kind == .archive, let other = jobs.first(where: { $0.id != job.id && $0.kind == .archive && $0.destination == job.destination && $0.fileStem == job.fileStem }) {
            lastError = "“\(other.name)” already makes archives called \(job.fileStem)-… in that folder. Choose another name or destination."
            return false
        }
        guard await tasks.save(job.task) else { lastError = tasks.lastError; return false }
        if let index = jobs.firstIndex(where: { $0.id == job.id }) { jobs[index] = job } else { jobs.append(job) }
        return persist()
    }

    func setEnabled(_ job: BackupJob, _ enabled: Bool) async {
        var updated = job
        updated.isEnabled = enabled
        _ = await save(updated)
    }

    func runNow(_ job: BackupJob) async {
        guard let task = task(for: job) else { lastError = "Save the backup first."; return }
        await tasks.runNow(task)
        lastError = tasks.lastError
    }

    func delete(_ job: BackupJob) async {
        if let task = task(for: job) {
            await tasks.delete(task)
            guard !tasks.tasks.contains(where: { $0.id == job.id }) else { lastError = tasks.lastError; return }
        }
        jobs.removeAll { $0.id == job.id }
        _ = persist()
    }

    private func persist() -> Bool {
        do { try SettingsFile.save(jobs, name: Self.settingsName); return true } catch {
            lastError = "Couldn't save the backup list: \(error.localizedDescription)"
            return false
        }
    }
}
#endif
