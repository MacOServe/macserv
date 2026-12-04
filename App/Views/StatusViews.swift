import SwiftUI

extension ServiceController.State {
    var color: Color {
        switch self {
        case .running: .green
        case .partiallyRunning, .helperUnavailable: .orange
        case .someStopped: .yellow
        case .failed: .red
        case .working, .unknown: .blue
        case .stopped, .notInstalled: .gray
        }
    }
}

struct StatusDot: View {
    let state: ServiceController.State

    var body: some View {
        Circle()
            .fill(state.color)
            .frame(width: 8, height: 8)
            .accessibilityLabel(state.title)
    }
}

struct StatusBadge: View {
    let state: ServiceController.State

    var body: some View {
        HStack(spacing: 6) {
            if state == .working {
                ProgressView().controlSize(.small)
            } else {
                StatusDot(state: state)
            }
            Text(state.title)
                .foregroundStyle(.secondary)
        }
    }
}

/// Shown wherever a feature needs the helper and it isn't ready.
struct HelperBanner: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?

    var body: some View {
        let helper = model.helper
        if !helper.isReady {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield").foregroundStyle(.orange)
                if helper.isOutdated, let deadline = helper.replacementDeadline {
                    HelperReplacementCountdown(deadline: deadline)
                } else {
                    Text(helper.isUnresponsive || helper.registration == .requiresApproval
                         ? "Turn MacServ on in Login Items so it can manage services."
                         : "The helper isn't enabled, so MacServ can't manage services.")
                        .lineLimit(1)
                }
                Spacer()
                if helper.isUnresponsive || helper.registration == .requiresApproval {
                    Button("Open Login Items…") { helper.openLoginItemsSettings() }
                }
                Button("Set Up…") { model.isShowingSetup = true }
            }
            .padding(10)
            .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// "Waiting for the previous helper to quit… 23 s", updated every second.
struct HelperReplacementCountdown: View {
    let deadline: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = max(0, Int(deadline.timeIntervalSince(context.date).rounded(.up)))
            Text(seconds > 0 ? "Updating the helper… \(seconds) s" : "Connecting to the updated helper…")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}
