import SwiftUI

enum SidebarItem: Hashable {
    case overview
    #if SYSTEM_SERVICES
    case quickSetup
    case certificates
    #endif
    #if SYSTEM_SERVICES
    case containers
    case fileSharing
    case users
    case builtIn
    #endif
    #if SYSTEM_SERVICES
    case tasks
    case backups
    case power
    case apps
    #endif
    case systemInfo
    #if !SYSTEM_SERVICES
    case sharing
    case databases
    case websites
    #endif
    case service(String)
    #if SYSTEM_SERVICES
    case homebrew
    #endif
    case activity
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: SidebarItem? = .overview
    @State private var offerMove = false
    @State private var moveError: String?
    @State private var finishingImport = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Server") {
                    Label {
                        HStack {
                            Text("Overview")
                            if !model.monitor.alerts.isEmpty {
                                Spacer()
                                Text("\(model.monitor.alerts.count)")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .help("Alerts")
                            }
                        }
                    } icon: {
                        Image(systemName: "server.rack")
                    }
                    .tag(SidebarItem.overview)
                    #if SYSTEM_SERVICES
                    Label("Quick Set-up", systemImage: "wand.and.stars").tag(SidebarItem.quickSetup)
                    Label("Certificates", systemImage: "checkmark.seal").tag(SidebarItem.certificates)
                    #endif
                }
                Section("Services") {
                    // PHP lives in Web's PHP tab.
                    ForEach(model.activeServices.filter { $0.id != "php" }) { controller in
                        ServiceSidebarRow(controller: controller).tag(SidebarItem.service(controller.id))
                    }
                    #if SYSTEM_SERVICES
                    if model.components.isEnabled(.containers) {
                        Label {
                            HStack {
                                Text("Containers")
                                Spacer()
                                StatusDot(state: model.containers.overallState)
                            }
                        } icon: {
                            Image(systemName: "shippingbox")
                        }
                        .tag(SidebarItem.containers)
                    }
                    if model.components.isEnabled(.fileSharing) {
                        Label {
                            HStack {
                                Text("File Sharing")
                                Spacer()
                                StatusDot(state: model.fileSharing.isEnabled ? .running : .stopped)
                            }
                        } icon: {
                            Image(systemName: "folder.badge.person.crop")
                        }
                        .tag(SidebarItem.fileSharing)
                        Label("Users & Groups", systemImage: "person.2").tag(SidebarItem.users)
                    }
                    #endif
                }
                #if SYSTEM_SERVICES
                Section("Apps") {
                    Label("Apps", systemImage: "square.grid.2x2").tag(SidebarItem.apps)
                }
                #endif
                Section("This Mac") {
                    #if !SYSTEM_SERVICES
                    Label("Websites", systemImage: "globe.badge.chevron.backward").tag(SidebarItem.websites)
                    Label("Sharing", systemImage: "person.2.wave.2").tag(SidebarItem.sharing)
                    Label("Databases", systemImage: "cylinder.split.1x2").tag(SidebarItem.databases)
                    #endif
                    #if SYSTEM_SERVICES
                    Label("Built-in Services", systemImage: "macwindow.on.rectangle").tag(SidebarItem.builtIn)
                    #endif
                    #if SYSTEM_SERVICES
                    Label("Scheduled Tasks", systemImage: "calendar.badge.clock").tag(SidebarItem.tasks)
                    Label("Backups", systemImage: "externaldrive.badge.timemachine").tag(SidebarItem.backups)
                    #endif
                    #if SYSTEM_SERVICES
                    Label {
                        HStack {
                            Text("Power")
                            if model.keepAwake.isOn {
                                Spacer()
                                Image(systemName: "sun.max.fill").foregroundStyle(.secondary).help("Preventing sleep")
                            }
                        }
                    } icon: {
                        Image(systemName: "power")
                    }
                    .tag(SidebarItem.power)
                    #endif
                }
                Section("Maintenance") {
                    Label("System Information", systemImage: "info.circle").tag(SidebarItem.systemInfo)
                    #if SYSTEM_SERVICES
                    Label {
                        HStack {
                            Text("Homebrew")
                            if model.homebrew.outdatedCount > 0 {
                                Spacer()
                                Text("\(model.homebrew.outdatedCount)").monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: "shippingbox")
                    }
                    .tag(SidebarItem.homebrew)
                    #endif
                    Label("Activity", systemImage: "list.bullet.rectangle").tag(SidebarItem.activity)
                    SettingsLink {
                        Label("Settings…", systemImage: "gearshape")
                    }
                    .buttonStyle(.plain)
                    HelpSidebarButton()
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
        } detail: {
            switch selection {
            case .overview, nil:
                OverviewView(selection: $selection)
            #if SYSTEM_SERVICES
            case .quickSetup:
                WizardsView()
            case .certificates:
                CertificatesView()
            #endif
            #if SYSTEM_SERVICES
            case .containers:
                ContainersView()
            case .fileSharing:
                FileSharingView()
            case .users:
                UsersView()
            case .builtIn:
                BuiltInView(selection: $selection)
            #endif
            #if SYSTEM_SERVICES
            case .tasks:
                TasksView()
            case .backups:
                BackupsView(selection: $selection)
            #endif
            #if SYSTEM_SERVICES
            case .power:
                PowerView()
            case .apps:
                AppsView()
            #endif
            case .systemInfo:
                SystemInfoView()
            #if !SYSTEM_SERVICES
            case .sharing:
                SharingView()
            case .databases:
                DatabasesView()
            case .websites:
                WebsitesView(selection: $selection)
            #endif
            case .service(let id):
                if id == "php", let web = model.controller(id: "apache") {
                    // PHP is a tab of Web.
                    ServiceDetailView(controller: web, selection: $selection, initialTab: .php).id("apache-php")
                } else if let controller = model.controller(id: id) {
                    ServiceDetailView(controller: controller, selection: $selection)
                        .id(id)
                }
            #if SYSTEM_SERVICES
            case .homebrew:
                HomebrewView()
            #endif
            case .activity:
                ActivityView()
            }
        }
        #if SYSTEM_SERVICES
        .sheet(isPresented: Bindable(model).isShowingSetup) {
            SetupAssistantView()
        }
        .sheet(isPresented: $finishingImport) { FinishImportSheet() }
        #endif
        #if SYSTEM_SERVICES
        .alert("Move MacServ to your Applications folder?", isPresented: $offerMove) {
            Button("Move to Applications") {
                do { try ApplicationsFolder.moveAndRelaunch() } catch { moveError = error.localizedDescription }
            }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("MacServ works best from Applications: its helper's approval is tied to where MacServ is, so moving it later means approving it again.")
        }
        .alert("MacServ couldn't move itself", isPresented: Binding(get: { moveError != nil }, set: { if !$0 { moveError = nil } })) {
            Button("OK") {}
        } message: {
            Text("\(moveError ?? "") Drag MacServ to Applications in the Finder instead.")
        }
        .onAppear {
            offerMove = ApplicationsFolder.shouldOfferMove
            // Opened again by an import: carry on with it.
            finishingImport = model.migration.pending != nil
        }
        #endif
        #if SYSTEM_SERVICES
        .task {
            // Notice when the user approves the helper in System Settings.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                #if SYSTEM_SERVICES
                if !model.helper.isReady, !model.isShowingSetup {
                    await model.helper.refresh()
                }
                #endif
                await model.runStartupTasks()
            }
        }
        #endif
    }
}

struct ServiceSidebarRow: View {
    let controller: ServiceController

    var body: some View {
        Label {
            HStack {
                Text(controller.module.displayName)
                Spacer()
                StatusDot(state: controller.state)
            }
        } icon: {
            Image(systemName: controller.module.symbolName)
        }
    }
}

/// Opens the Help window from the sidebar.
private struct HelpSidebarButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: "help") } label: {
            Label("Help", systemImage: "questionmark.circle")
        }
        .buttonStyle(.plain)
    }
}
