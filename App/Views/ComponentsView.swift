import SwiftUI

/// The parts of MacServ that can be switched off (and, later, swapped for alternatives).
enum Component: String, CaseIterable, Identifiable, Codable, Sendable {
    case web = "apache", php
    #if SYSTEM_SERVICES
    case mariadb, postgresql, valkey
    #endif
    #if SIGN_IN
    case signIn = "signin"
    #endif
    #if SYSTEM_SERVICES
    case containers, fileSharing
    #endif

    var id: String { rawValue }

    var title: String {
        switch self {
        case .web: "Web (Apache)"
        case .php: "PHP"
        #if SYSTEM_SERVICES
        case .mariadb: "MariaDB"
        case .postgresql: "PostgreSQL"
        case .valkey: "Caching (Valkey)"
        #endif
        #if SIGN_IN
        case .signIn: "Sign-in"
        #endif
        #if SYSTEM_SERVICES
        case .containers: "Containers"
        case .fileSharing: "File Sharing and Users & Groups"
        #endif
        }
    }

    var symbol: String {
        switch self {
        case .web: "globe"
        case .php: "chevron.left.forwardslash.chevron.right"
        #if SYSTEM_SERVICES
        case .mariadb: "cylinder.split.1x2"
        case .postgresql: "cylinder.split.1x2.fill"
        case .valkey: "memorychip"
        #endif
        #if SIGN_IN
        case .signIn: "person.badge.key"
        #endif
        #if SYSTEM_SERVICES
        case .containers: "shippingbox"
        case .fileSharing: "folder.badge.person.crop"
        #endif
        }
    }

    var summary: String {
        switch self {
        case .web: "Websites, HTTPS, proxying and caching"
        case .php: "PHP for websites, through PHP-FPM (in Web's PHP tab)"
        #if SYSTEM_SERVICES
        case .mariadb: "MySQL-compatible databases and backups"
        case .postgresql: "PostgreSQL databases and backups, for apps that need it"
        case .valkey: "An in-memory store (Redis-compatible) for apps' caches and queues"
        #endif
        #if SIGN_IN
        case .signIn: "One sign-in (Authelia) in front of websites and apps, with optional second factor"
        #endif
        #if SYSTEM_SERVICES
        case .containers: "Linux containers with Apple's container tool"
        case .fileSharing: "SMB shares with macOS's own server, and sharing-only accounts"
        #endif
        }
    }

    /// Planned alternatives, shown so it's clear where they'll go.
    var alternatives: String? {
        switch self {
        case .web: "Nginx, Caddy"
        case .php: nil
        #if SYSTEM_SERVICES
        case .mariadb: "MySQL"
        case .postgresql, .valkey: nil
        #endif
        #if SIGN_IN
        case .signIn: nil
        #endif
        #if SYSTEM_SERVICES
        case .containers: "Docker-compatible API (socktainer)"
        case .fileSharing: "Samba"
        #endif
        }
    }
}

/// Which components are on. Stored per Mac; everything is on unless switched off.
@MainActor @Observable
final class ComponentSettings {
    private(set) var disabled: Set<Component>

    /// Off until chosen (in the setup assistant or Components): the databases and Valkey. A Mac
    /// where one is already set up keeps it.
    #if SYSTEM_SERVICES
    static let databases: Set<Component> = [.mariadb, .postgresql, .valkey]
    #else
    static let databases: Set<Component> = []
    #endif
    #if SIGN_IN
    static let offForNewInstalls: Set<Component> = databases.union([.signIn])
    #else
    static let offForNewInstalls: Set<Component> = databases
    #endif

    init() {
        let defaults = UserDefaults.standard
        var disabled = Set((defaults.stringArray(forKey: "disabledComponents") ?? []).compactMap(Component.init(rawValue:)))
        // Components this Mac hasn't seen before start as new installs do. (Before this list
        // was kept, every Mac had seen the first five.)
        let seen: Set<String> = defaults.stringArray(forKey: "knownComponents").map(Set.init)
            ?? (defaults.object(forKey: "disabledComponents") != nil ? ["apache", "php", "mariadb", "containers", "fileSharing"] : [])
        for component in Component.allCases where !seen.contains(component.rawValue)
            && Self.offForNewInstalls.contains(component) && !Self.isInUse(component) {
            disabled.insert(component)
        }
        self.disabled = disabled
        defaults.set(disabled.map(\.rawValue).sorted(), forKey: "disabledComponents")
        defaults.set(Component.allCases.map(\.rawValue), forKey: "knownComponents")
    }

    private static func isInUse(_ component: Component) -> Bool {
        switch component {
        #if SYSTEM_SERVICES
        case .mariadb: FileManager.default.fileExists(atPath: MariaDBPaths.setUpMarker) || SettingsFile.load(MariaDBSettings.self, name: "mariadb") != nil
        case .postgresql: FileManager.default.fileExists(atPath: PostgreSQLPaths.setUpMarker)
        case .valkey: FileManager.default.fileExists(atPath: ValkeyPaths.config)
        #endif
        #if SIGN_IN
        case .signIn: FileManager.default.fileExists(atPath: SignInPaths.config)
        #endif
        default: false
        }
    }

    func isEnabled(_ component: Component) -> Bool { !disabled.contains(component) }

    func set(_ component: Component, enabled: Bool) {
        if enabled { disabled.remove(component) } else { disabled.insert(component) }
        UserDefaults.standard.set(disabled.map(\.rawValue).sorted(), forKey: "disabledComponents")
    }
}

#if SYSTEM_SERVICES
struct ComponentsView: View {
    @Environment(AppModel.self) private var model
    @State private var turningOff: Component?
    @State private var isWorking = false

    var body: some View {
        Form {
            Section {
                ForEach(Component.allCases) { component in
                    HStack(spacing: 12) {
                        Image(systemName: component.symbol).frame(width: 24).foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(component.title).font(.headline)
                            Text(component.summary).font(.callout).foregroundStyle(.secondary)
                            if let alternatives = component.alternatives {
                                Text("Alternatives planned: \(alternatives)").font(.caption).foregroundStyle(.tertiary)
                            }
                        }
                        Spacer()
                        Toggle(component.title, isOn: Binding(
                            get: { model.components.isEnabled(component) },
                            set: { on in
                                if on { model.components.set(component, enabled: true) } else { turningOff = component }
                            }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .disabled(isWorking)
                    }
                    .padding(.vertical, 2)
                }
            } footer: {
                Text("A component that's off is stopped and hidden, and isn't monitored, updated or started. Its settings, data and Homebrew package are kept, so turning it back on brings it back as it was. Later, alternatives (and Apps) will be chosen here too.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Components")
        .confirmationDialog("Turn off \(turningOff?.title ?? "")?", isPresented: Binding(get: { turningOff != nil }, set: { if !$0 { turningOff = nil } }),
                            presenting: turningOff) { component in
            Button("Stop and Turn Off", role: .destructive) {
                Task {
                    isWorking = true
                    defer { isWorking = false }
                    // Only hidden once it's really stopped, so nothing keeps running out of sight.
                    if await model.stop(component) { model.components.set(component, enabled: false) }
                }
            }
        } message: { component in
            Text(message(for: component))
        }
    }

    private func message(for component: Component) -> String {
        switch component {
        case .web: "Apache stops, so websites go offline. Their settings are kept."
        case .php: "PHP stops, so websites using it can't run their PHP pages."
        #if SYSTEM_SERVICES
        case .mariadb: "MariaDB stops, so websites and apps using its databases stop working. The databases and backups are kept."
        case .postgresql: "PostgreSQL stops, so apps using its databases stop working. The databases and backups are kept."
        case .valkey: "Valkey stops, so apps using it lose their cache or queue until it's back. Its data is kept."
        #endif
        #if SIGN_IN
        case .signIn: "Sign-in stops, so websites that need it can't be reached (they don't open up). People and settings are kept."
        #endif
        #if SYSTEM_SERVICES
        case .containers: "Every container and Apple's container services stop. Containers, volumes and settings are kept."
        case .fileSharing: "File Sharing is turned off, so shares can't be reached. Shares, accounts and groups are kept."
        #endif
        }
    }
}
#endif
