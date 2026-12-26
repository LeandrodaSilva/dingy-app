import CompanionCore
import SwiftUI

struct ProjectEditor: View {
    @EnvironmentObject private var store: MobileStore
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss
    @State var project: WorkProject
    @State private var saving = false

    var body: some View {
        Form {
            Section {
                TextField("Project name", text: $project.name)
                TextField("Shared project notes", text: $project.notes, axis: .vertical).lineLimit(4...12)
            } footer: {
                Text("Notes stay on this phone until you send a step to an agent with access. Previously sent text stays in its conversation.")
            }
            Section {
                ForEach(session.state.bots.filter { $0.hidden != true }) { bot in
                    DisclosureGroup(bot.name) {
                        Toggle("Assign steps", isOn: grant(bot.id, \.assign))
                        Toggle("Include project notes", isOn: grant(bot.id, \.readNotes))
                        Toggle("Receive previous output", isOn: grant(bot.id, \.receiveOutput))
                    }
                }
            } header: { Text("Workflow permissions") } footer: {
                Text("Choose which agents can receive workflow prompts. Their computer and tool access is managed separately on the server.")
            }
            Button("Save project") { save() }
                .disabled(saving || project.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || project.notes.count > 10000)
            if let error = session.actionError { Text(error).foregroundStyle(.red) }
        }.navigationTitle("Project")
    }

    private func grant(_ agent: String, _ key: WritableKeyPath<ProjectAccess, Bool>) -> Binding<Bool> {
        Binding(get: { project.access[agent, default: ProjectAccess()][keyPath: key] },
                set: { project.access[agent, default: ProjectAccess()][keyPath: key] = $0 })
    }

    private func save() {
        saving = true
        Task {
            defer { saving = false }
            guard await session.verifyOwner("Save project permissions and notes") else { return }
            store.change { file in
                if let index = file.projects.firstIndex(where: { $0.id == project.id }) {
                    file.projects[index] = project
                } else { file.projects.append(project) }
                file.record("Saved project permissions · " + project.id.uuidString)
            }
            dismiss()
        }
    }
}

struct TaskEditor: View {
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var store: MobileStore
    @Environment(\.dismiss) private var dismiss
    @State private var task = WorkItem(projectID: UUID())

    private var project: WorkProject? { store.data.projects.first { $0.id == task.projectID } }

    var body: some View {
        Form {
            Section {
                TextField("Task title", text: $task.title)
                if !store.data.projects.isEmpty {
                    Picker("Project", selection: $task.projectID) {
                        ForEach(store.data.projects) { project in Text(project.name).tag(project.id) }
                    }
                }
                NavigationLink("New project") { ProjectEditor(project: WorkProject()) }
            }
            if let project {
                Section("Workflow") {
                    ForEach($task.steps) { $step in
                        VStack(alignment: .leading, spacing: 10) {
                            let first = step.id == task.steps.first?.id
                            Label(first ? "Start" : "Next step", systemImage: first ? "play.circle" : "arrow.down.circle")
                                .font(.caption).foregroundStyle(.secondary)
                            TextField("Instructions", text: $step.instructions, axis: .vertical)
                            Picker("Agent", selection: $step.agent) {
                                Text("Automatic").tag("")
                                ForEach(allowed(project)) { bot in Text(bot.name).tag(bot.id) }
                            }
                            if !first {
                                TextField("Only if output contains…", text: $step.condition)
                                Toggle("Include previous output", isOn: $step.forward)
                            }
                        }
                    }
                    .onMove { task.steps.move(fromOffsets: $0, toOffset: $1); normalize() }
                    .onDelete { task.steps.remove(atOffsets: $0); normalize() }
                    Button("Add step") { task.steps.append(WorkStep()) }.disabled(task.steps.count >= 20)
                }
                if allowed(project).isEmpty {
                    NavigationLink("Allow agents in this project") { ProjectEditor(project: project) }
                }
                Button("Add to board") {
                    store.change { $0.items.insert(task, at: 0); $0.record("Created workflow") }
                    dismiss()
                }.disabled(invalid(project))
            }
        }
        .navigationTitle("New task")
        .toolbar { EditButton() }
        .onAppear { if project == nil, let last = store.data.projects.last { task.projectID = last.id } }
        .onValueChange(of: task.projectID) { _ in
            for i in task.steps.indices { task.steps[i].agent = "" }
        }
    }

    private func normalize() {
        if task.steps.isEmpty { task.steps.append(WorkStep()) }
        task.steps[0].condition = ""
        task.steps[0].forward = false
    }

    private func allowed(_ project: WorkProject) -> [Bot] {
        session.state.bots.filter { $0.hidden != true && project.access[$0.id]?.assign == true }
    }

    private func invalid(_ project: WorkProject) -> Bool {
        task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || task.steps.contains { step in
            step.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                !allowed(project).contains { bot in
                    (step.agent.isEmpty || step.agent == bot.id) && (!step.forward || project.access[bot.id]?.receiveOutput == true)
                }
        }
    }
}

struct WorkDetail: View {
    let id: UUID
    @EnvironmentObject private var session: Session
    @EnvironmentObject private var store: MobileStore
    @State private var instances = [Instance]()
    @State private var warning: String?
    @State private var submitting = false
    @State private var confirmStop = false
    @Environment(\.scenePhase) private var phase
    @State private var sequence: ApprovedSequence?
    @State private var visible = false

    private struct Target {
        let id: String
        let name: String
        let threadId: String
        let modelSelection: ModelSelection
    }

    private struct ApprovedSequence {
        let project: WorkProject
        let targets: [UUID: Target]
    }

    private var item: WorkItem? { store.data.items.first { $0.id == id } }

    var body: some View {
        Form {
            if let item {
                Section {
                    Text(item.title).font(.headline)
                    Picker("Status", selection: Binding(get: { item.lane }, set: { store.move(item, to: $0) })) {
                        ForEach(WorkLane.allCases, id: \.self) { lane in Text(LocalizedStringKey(lane.rawValue)).tag(lane) }
                    }.disabled(item.awaiting != nil || item.next == nil)
                }
                if let output = item.output {
                    Section("Latest result") { Text(output).textSelection(.enabled) }
                }
                if sequence != nil {
                    Button("Pause after this step") { sequence = nil }
                }
                if let pending = item.awaiting {
                    waiting(pending)
                } else if let step = item.next, item.lane != .done,
                          let project = store.data.projects.first(where: { $0.id == item.projectID }) {
                    review(step, project: project, item: item)
                    if item.index + 1 < item.steps.count {
                        sequenceReview(project, item: item)
                    }
                }
                if let warning { Text(warning).foregroundStyle(.red) }
                Section("Steps") {
                    ForEach(item.steps) { step in
                        Label(step.instructions, systemImage: step.id == item.next?.id ? "arrow.right.circle.fill" : "circle")
                        if !step.condition.isEmpty { Text("If output contains “\(step.condition)”").font(.caption) }
                    }
                }
            }
        }
        .navigationTitle("Workflow")
        .onAppear { visible = true }
        .onDisappear { visible = false; sequence = nil }
        .onValueChange(of: phase) { if $0 == .background { sequence = nil } }
        .onValueChange(of: session.status) { if $0 != .live { sequence = nil } }
        .onValueChange(of: item?.index) { _ in
            if let sequence { advance(sequence) }
        }
        .task(id: session.status == .live) { if session.status == .live { instances = await session.modelInstances() } }
    }

    @ViewBuilder
    private func sequenceReview(_ project: WorkProject, item: WorkItem) -> some View {
        let remaining = Array(item.steps.dropFirst(item.index))
        let targets = Dictionary(remaining.compactMap { step -> (UUID, Target)? in
            guard !step.forward, let bot = step.recipient(in: project, bots: session.state.bots) else { return nil }
            return (step.id, Target(id: bot.id, name: bot.name, threadId: bot.threadId, modelSelection: bot.currentTaskModelSelection))
        }, uniquingKeysWith: { first, _ in first })
        if targets.count == remaining.count {
            Section("Run as a sequence") {
                DisclosureGroup("Review recipients and instructions") {
                    ForEach(remaining) { step in
                        if let bot = targets[step.id] {
                            VStack(alignment: .leading) {
                                Text(bot.name).font(.headline)
                                Text(step.instructions)
                                if !step.condition.isEmpty { Text("If output contains “\(step.condition)”").font(.caption) }
                                if project.access[bot.id]?.readNotes == true { Text(project.notes).font(.caption) }
                            }
                        }
                    }
                }
                Text("Runs on this screen while connected. Each step waits for a reply. Forwarding output requires separate review.")
                    .font(.caption)
                Button("Run remaining steps") {
                    submitting = true
                    Task {
                        defer { submitting = false }
                        guard await session.verifyOwner("Run the listed workflow steps"), self.item == item else { return }
                        let plan = ApprovedSequence(project: project, targets: targets)
                        sequence = plan
                        advance(plan)
                    }
                }.disabled(submitting || session.status != .live)
            }
        }
    }

    private func advance(_ plan: ApprovedSequence) {
        guard let item, let step = item.next, item.lane != .done else { sequence = nil; return }
        guard visible, phase != .background, session.status == .live, !step.forward,
              store.data.projects.contains(plan.project), let target = plan.targets[step.id],
              let live = step.recipient(in: plan.project, bots: session.state.bots.filter { $0.id == target.id }),
              live.threadId == target.threadId, live.currentTaskModelSelection == target.modelSelection,
              !session.state.pendingCardThreads.contains(live.threadId),
              let prompt = step.prompt(for: live, project: plan.project, previous: item.output),
              store.queue(chat: .bot(live), text: prompt, item: item)
        else {
            sequence = nil
            warning = "Sequence paused. Review the next step."
            return
        }
    }

    private func waiting(_ pending: PendingStep) -> some View {
        Section("Waiting for reply") {
            Button("Open conversation") {
                OperationRouter.shared.route = nil
                session.openChat(threadId: pending.thread)
            }
            if !store.data.outbox.contains(where: { $0.id == pending.id }) {
                Button("Stop tracking", role: .destructive) { confirmStop = true }
                    .confirmationDialog("The agent may still finish. Retrying could duplicate the work.", isPresented: $confirmStop) {
                        Button("Stop tracking", role: .destructive) {
                            sequence = nil
                            store.change { file in
                                if let i = file.items.firstIndex(where: { $0.awaiting == pending }) {
                                    file.items[i].awaiting = nil
                                    file.record("Stopped tracking a workflow reply")
                                }
                            }
                        }
                    }
            }
        }
        .task(id: pending.id) { await session.loadThreadIfNeeded(pending.thread) }
    }

    private func review(_ step: WorkStep, project: WorkProject, item: WorkItem) -> some View {
        Section("Review step \(item.index + 1)") {
            if let bot = step.recipient(in: project, bots: session.state.bots),
               let prompt = step.prompt(for: bot, project: project, previous: item.output) {
                LabeledContent("Agent", value: bot.name)
                LabeledContent("Current model", value: bot.currentTaskModelSelection.model)
                if let suggestion = step.suggestion(for: bot, instances: instances), suggestion.model != bot.modelSelection.model {
                    Button("Switch this conversation to \(suggestion.model)") {
                        Task {
                            guard await session.verifyOwner("Change the model for this conversation") else { return }
                            if await session.updateModel(suggestion, for: bot) == nil { warning = session.actionError }
                            else { store.change { $0.record("Changed conversation model · " + bot.id) } }
                        }
                    }
                    Text("Suggested by task complexity and model family. Prices vary.").font(.caption)
                }
                Text(prompt).textSelection(.enabled)
                Button("Send to \(bot.name)") {
                    submitting = true
                    Task {
                        defer { submitting = false }
                        guard await session.verifyOwner("Send the reviewed step to " + bot.name) else { return }
                        if !store.queue(chat: .bot(bot), text: prompt, item: item) {
                            warning = "Could not queue this step. Check your connection and project permissions."
                        } else { warning = nil }
                    }
                }.disabled(session.status != .live || submitting || sequence != nil)
            } else { Text("No eligible agent is free. Check project permissions and connection.") }
        }
    }
}
