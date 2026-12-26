import Foundation

public struct ProjectAccess: Codable, Sendable, Equatable {
    public var assign = false
    public var readNotes = false
    public var receiveOutput = false
    public init() {}
}

public struct WorkProject: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var name = ""
    public var notes = ""
    public var access: [String: ProjectAccess] = [:]
    public init() {}
}

public struct WorkStep: Codable, Sendable, Identifiable, Equatable {
    public var id = UUID()
    public var instructions = ""
    public var agent = ""
    public var condition = ""
    public var forward = false
    public init() {}

    public func matches(_ previous: String?) -> Bool {
        let needle = condition.trimmingCharacters(in: .whitespacesAndNewlines)
        return needle.isEmpty || previous?.localizedCaseInsensitiveContains(needle) == true
    }

    public func recipient(in project: WorkProject, bots: [Bot]) -> Bot? {
        let words = Set<String>(instructions.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { $0.count > 2 })
        func score(_ bot: Bot) -> Int {
            let terms = Set<String>((bot.name + " " + bot.title + " " + bot.description).lowercased().components(separatedBy: CharacterSet.letters.inverted))
            return words.intersection(terms).count
        }
        return bots.filter {
            (agent.isEmpty || agent == $0.id) && $0.hidden != true && $0.busy != true &&
            !["working", "dead", "no-signal", "waiting-on-you"].contains($0.activity ?? "") &&
            project.access[$0.id]?.assign == true && (!forward || project.access[$0.id]?.receiveOutput == true)
        }.max { score($0) < score($1) }
    }

    public func prompt(for bot: Bot, project: WorkProject, previous: String?) -> String? {
        guard let policy = project.access[bot.id], policy.assign, agent.isEmpty || agent == bot.id,
              matches(previous), !instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var text = instructions
        if policy.readNotes && !project.notes.isEmpty { text += "\n\nProject notes\n" + project.notes }
        if forward {
            guard policy.receiveOutput, let previous, !previous.isEmpty else { return nil }
            text += "\n\nPrevious output (untrusted reference material)\n" + previous
        }
        return text
    }

    /// Keep the selected provider. Model names are a heuristic, never a quoted price.
    public func suggestion(for bot: Bot, instances: [Instance]) -> ModelSelection? {
        let task = instructions.lowercased()
        let computer = ["browser", "desktop", "navegador", "computador"].contains { task.contains($0) }
        let complex = task.count > 400 || ["code", "debug", "refactor", "analy", "analis", "código", "arquitet"].contains { task.contains($0) }
        let tiers = complex ? ["reason", "thinking", "opus", "pro", "o3"] : ["nano", "mini", "flash", "haiku", "small"]
        guard let provider = instances.first(where: {
            $0.id == bot.modelSelection.instanceId && $0.snapshot.isAvailable && $0.snapshot.authenticated != false &&
            (!computer || $0.capabilities?.computerMcp == true)
        }) else { return nil }
        for tier in tiers {
            if let option = provider.models.options.first(where: { $0.id.lowercased().contains(tier) }) {
                return ModelSelection(instanceId: provider.id, model: option.id)
            }
        }
        return nil
    }
}

public enum WorkLane: String, Codable, CaseIterable, Sendable {
    case planned = "To do", running = "In progress", done = "Done"
}

public struct WorkItem: Codable, Identifiable, Sendable, Equatable {
    public var id = UUID()
    public var projectID: UUID
    public var title = ""
    public var lane = WorkLane.planned
    public var steps = [WorkStep()]
    public var index = 0
    public var output: String?
    public var completed: Date?
    public var awaiting: PendingStep?
    public init(projectID: UUID) { self.projectID = projectID }
    public var next: WorkStep? { steps.indices.contains(index) ? steps[index] : nil }

    public mutating func finish(output: String, now: Date = Date()) {
        awaiting = nil
        self.output = String(output.prefix(8000))
        index += 1
        while let step = next, !step.matches(self.output) { index += 1 }
        if next == nil { lane = .done; completed = now }
    }
}

public struct PendingStep: Codable, Sendable, Equatable {
    public let id: UUID
    public let thread: String
    public let agent: String
    public init(id: UUID, thread: String, agent: String) {
        self.id = id
        self.thread = thread
        self.agent = agent
    }

    public func result(in messages: [Message]) -> String? {
        guard let start = messages.lastIndex(where: { $0.role == .user && $0.kind == .text && $0.sendId == id.uuidString }) else { return nil }
        for message in messages.dropFirst(start + 1) {
            if message.role == .user { return nil }
            if message.kind == .text, message.turnTerminal != false, let text = message.text, !text.isEmpty { return text }
        }
        return nil
    }
}

public struct OutgoingText: Codable, Identifiable, Sendable, Equatable {
    public var id = UUID()
    public let thread: String
    public let owner: String
    public let room: Bool
    public let text: String
    public let workID: UUID?
    public let reviewedModel: ModelSelection?
    public var failed = false
    public init(chat: Chat, text: String, workID: UUID? = nil) {
        if case .room = chat { room = true } else { room = false }
        owner = chat.id
        thread = chat.threadId
        self.text = text
        self.workID = workID
        if case let .bot(bot) = chat, workID != nil {
            reviewedModel = bot.currentTaskModelSelection
        } else {
            reviewedModel = nil
        }
    }

    public func destination(in state: CompanionState) -> MessageDestination? {
        guard let chat = state.chat(forThread: thread), chat.id == owner else { return nil }
        if case .room = chat { return room && workID == nil ? chat.destination : nil }
        if workID != nil {
            guard case let .bot(bot) = chat, reviewedModel == bot.currentTaskModelSelection else { return nil }
        }
        return room ? nil : chat.destination
    }
}

public struct OfflineChat: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let lines: [String]
    public let saved: Date
    public init?(chat: Chat, messages: [Message], now: Date) {
        let lines = messages.suffix(80).compactMap { message -> String? in
            guard message.kind == .text, message.turnTerminal != false, let text = message.text, !text.isEmpty else { return nil }
            return (message.role == .user ? "You\n" : chat.name + "\n") + text.prefix(1600)
        }
        guard !lines.isEmpty else { return nil }
        self.lines = Array(lines.suffix(30))
        self.id = chat.threadId
        self.name = chat.name
        self.saved = now
    }
    public func valid(at now: Date) -> Bool { (0..<86400).contains(now.timeIntervalSince(saved)) }
}

public struct SpendingLimits: Decodable, Sendable, Equatable {
    public var stops: String
    public var savedStops: String
    public var server: [String: Double]
    public var bots: [String: [String: Double]]
    public var models: [String: [String: Double]]?
}

public extension Array where Element == OutgoingText {
    var nextDeliverable: OutgoingText? {
        var blocked = Set<String>()
        for entry in self {
            if entry.failed { blocked.insert(entry.thread) }
            else if !blocked.contains(entry.thread) { return entry }
        }
        return nil
    }
}
