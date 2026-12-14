import AppKit
import Foundation
import Observation

/// Checks MacServ's GitHub releases for a newer version of MacServ itself, once a day while it's
/// open and on request (MacServ › Check for Updates…). It only looks: updating means
/// downloading the new version, or `brew upgrade --cask macserv` if Homebrew installed it.
@MainActor @Observable
final class AppUpdates {
    /// A newer release, if the last check found one.
    private(set) var available: AppRelease?
    private(set) var isChecking = false
    private(set) var lastError: String?
    private(set) var lastChecked: Date? {
        didSet { UserDefaults.standard.set(lastChecked, forKey: "lastAppUpdateCheck") }
    }

    var checksDaily: Bool {
        didSet { UserDefaults.standard.set(checksDaily, forKey: "appUpdateCheck") }
    }

    /// The version this copy says it is ("0.9.0-beta.2").
    let current: AppVersion?
    private var task: Task<Void, Never>?

    init(bundle: Bundle = .main) {
        current = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(AppVersion.init)
        checksDaily = UserDefaults.standard.object(forKey: "appUpdateCheck") as? Bool ?? true
        lastChecked = UserDefaults.standard.object(forKey: "lastAppUpdateCheck") as? Date
    }

    /// This edition checks for new versions (cut-down editions are updated another way).
    static var isOffered: Bool { Links.releasesAPI != nil }

    /// Installed by Homebrew's cask, so Homebrew should update it too.
    var installedWithHomebrew: Bool {
        #if SYSTEM_SERVICES
        Homebrew.candidatePaths.contains { brew in
            let prefix = ((brew as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
            return FileManager.default.fileExists(atPath: prefix + "/Caskroom/macserv")
        }
        #else
        false
        #endif
    }

    static let homebrewCommand = "brew upgrade --cask macserv"

    func start() {
        guard Self.isOffered, task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkIfDue()
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }

    private func checkIfDue() async {
        guard checksDaily else { return }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < 86_400 {
            return
        }
        await check()
    }

    /// Asks GitHub for MacServ's releases. Safe to call any time.
    func check() async {
        guard let api = Links.releasesAPI, let url = URL(string: api), let current, !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let releases = try JSONDecoder().decode([AppRelease].self, from: data)
            available = AppRelease.newest(in: releases, after: current)
            lastError = nil
            lastChecked = Date()
        } catch {
            lastError = "Couldn't reach GitHub to check for a new version (\(error.localizedDescription))."
        }
    }

    /// The release's page, with its download and what's new.
    func openReleasePage() {
        let page = available?.htmlURL ?? Links.appRepository + "/releases"
        if let url = URL(string: page), url.host() == "github.com" {
            NSWorkspace.shared.open(url)
        }
    }
}
