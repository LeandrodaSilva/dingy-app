import CompanionCore
import SwiftUI
import UserNotifications

struct OperationsView: View {
    let start: OperationRoute
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false
    @State private var requested = false

    var body: some View {
        NavigationStack {
            List {
                if let problem = store.problem {
                    Text(problem).foregroundStyle(.red)
                    Button("Retry") { store.resume() }
                }
                if store.ready {
                    summary
                    board
                    projects
                    tools
                } else if store.problem == nil { ProgressView() }
            }
            .navigationTitle("Operations")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { creating = true } label: { Label("New task", systemImage: "plus") }.disabled(!store.ready)
                }
            }
            .navigationDestination(isPresented: $creating) { TaskEditor() }
            .onValueChange(of: store.ready, initial: true) { ready in
                if ready && start == .newTask && !requested { requested = true; creating = true }
            }
        }
    }

    private var summary: some View {
        let agents = session.state.bots.filter { $0.hidden != true }
        let working = agents.filter { Chat.bot($0).busy }.count
        let finished = store.data.items.filter { $0.completed.map(Calendar.current.isDateInToday) == true }.count
        let pending = session.state.pendingApprovals
        return Section("Daily briefing") {
            if session.status != .live { Label("Offline · last known status", systemImage: "wifi.slash") }
            LabeledContent("Agents working", value: "\(working) / \(agents.count)")
            LabeledContent("Board tasks completed today", value: "\(finished)")
            LabeledContent("Awaiting approval", value: "\(pending.count)")
            ForEach(pending, id: \.message.id) { entry in
                Button(entry.message.card?.title ?? "Review request") {
                    dismiss()
                    session.openChat(threadId: entry.threadId)
                }
            }
            NavigationLink("Agents and activity") {
                List(agents) { bot in
                    NavigationLink { BotActivityView(bot: bot) } label: {
                        LabeledContent(bot.name, value: bot.activity ?? (Chat.bot(bot).busy ? "Working" : "Idle"))
                    }
                }.navigationTitle("Agents")
            }
            BriefingToggle()
        }
    }

    private var board: some View {
        Section("Board") {
            Button { creating = true } label: { Label("New task", systemImage: "plus") }
            if store.undo != nil { Button("Undo last move") { store.undoMove() } }
            ForEach(WorkLane.allCases, id: \.self) { lane in
                let items = store.data.items.filter { $0.lane == lane }
                DisclosureGroup {
                    ForEach(items) { item in
                        NavigationLink { WorkDetail(id: item.id) } label: {
                            VStack(alignment: .leading) {
                                Text(item.title)
                                Text(assignee(item)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } label: {
                    HStack {
                        Text(LocalizedStringKey(lane.rawValue))
                        Spacer()
                        Text(String(items.count)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func assignee(_ item: WorkItem) -> String {
        guard let step = item.next else { return "Completed" }
        let id = item.awaiting?.agent ?? step.agent
        return id.isEmpty ? String(localized: "Automatic assignment") : session.state.bot(id)?.name ?? id
    }

    private var projects: some View {
        Section("Projects and permissions") {
            ForEach(store.data.projects) { project in
                NavigationLink(project.name) { ProjectEditor(project: project) }
            }
            NavigationLink("New project") { ProjectEditor(project: WorkProject()) }
        }
    }

    private var tools: some View {
        Section("On this iPhone") {
            NavigationLink("Outbox and offline chats (\(store.data.outbox.count))") { OfflineView() }
            NavigationLink("Action history") {
                List(store.data.history) { entry in
                    VStack(alignment: .leading) {
                        Text(entry.event)
                        Text(entry.at.formatted()).font(.caption).foregroundStyle(.secondary)
                    }
                }.navigationTitle("Action history")
            }
            if session.pairedWithServer && session.canAdminister && session.phoneCredentialTransportIsProtected {
                NavigationLink("Remembered tools") { AgentPermissionsView() }
                NavigationLink("Spending limits") { BudgetView() }
                NavigationLink("Other sessions") { DeviceAccessView() }
            }
            NavigationLink("Device health") { DeviceHealthView() }
        }
    }
}

private struct BriefingToggle: View {
    @EnvironmentObject private var session: Session
    @State private var enabled = false
    @State private var busy = false
    @State private var failed = false
    private let center = UNUserNotificationCenter.current()
    private let id = "dingy.briefing"

    var body: some View {
        Toggle("Daily reminder at 9 AM", isOn: Binding(get: { enabled }, set: { value in
            busy = true
            Task { await schedule(value); busy = false }
        }))
        .disabled(busy)
        .task { enabled = await center.pendingNotificationRequests().contains { $0.identifier == id } }
        if failed { Text("Allow notifications to receive a daily reminder.") }
    }

    private func schedule(_ value: Bool) async {
        failed = false
        guard value else {
            NotificationCoordinator.shared.removeBriefing()
            enabled = false
            return
        }
        await session.enableNotifications()
        guard [.authorized, .provisional, .ephemeral].contains(session.notificationAuthorization) else { failed = true; return }
        do {
            try await NotificationCoordinator.shared.updateBriefing(session, enabling: true)
            enabled = true
        } catch { failed = true }
    }
}

private struct OfflineView: View {
    @EnvironmentObject private var store: MobileStore
    @EnvironmentObject private var session: Session

    var body: some View {
        List {
            Section {
                Toggle("Queue text while offline", isOn: Binding(get: { store.data.queueEnabled }, set: { value in
                    store.change { $0.queueEnabled = value }
                }))
                ForEach(store.data.outbox) { entry in
                    VStack(alignment: .leading) {
                        Text(entry.text).lineLimit(3)
                        Text(entry.failed ? "Unconfirmed" : "Waiting for confirmation").font(.caption)
                        HStack {
                            if entry.failed { Button("Retry") { store.retry(entry) }.disabled(session.status != .live) }
                            Button("Remove", role: .destructive) { store.cancel(entry) }.disabled(store.sending == entry.id)
                        }.buttonStyle(.borderless)
                    }
                }
            } header: { Text("Outbox") } footer: {
                Text("Queued messages send automatically on reconnect. Retry or remove an unconfirmed message to resume its conversation. Removing one cannot recall a message already received by the server. See Action history for confirmations.")
            }
            Section {
                Toggle("Keep recent chats offline", isOn: Binding(get: { store.data.cacheEnabled }, set: { value in
                    store.change { $0.cacheEnabled = value; if !value { $0.archive.removeAll() } }
                }))
                ForEach(store.data.archive.filter { $0.valid(at: Date()) }) { chat in
                    NavigationLink(chat.name) {
                        List(Array(chat.lines.enumerated()), id: \.offset) { line in Text(line.element).textSelection(.enabled) }
                            .navigationTitle(chat.name)
                    }
                }
            } header: { Text("Offline reading") } footer: {
                Text("Up to 30 recent text excerpts in each of 20 chats you leave. Available for 24 hours. Text can include private information.")
            }
            Section("Saved drafts") {
                ForEach(store.data.drafts.keys.sorted(), id: \.self) { key in
                    Text(store.data.drafts[key] ?? "").textSelection(.enabled)
                }
            }
        }.navigationTitle("Offline")
    }
}
