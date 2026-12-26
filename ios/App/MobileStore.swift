import Combine
import CompanionCore
import Foundation

struct JournalEntry: Codable, Identifiable, Sendable {
    var id = UUID()
    var at = Date()
    let event: String
}

struct WorkspaceFile: Codable, Sendable {
    var drafts = [String: String]()
    var archive = [OfflineChat]()
    var cacheEnabled = false
    var queueEnabled = false
    var projects = [WorkProject]()
    var items = [WorkItem]()
    var outbox = [OutgoingText]()
    var history = [JournalEntry]()

    mutating func record(_ event: String) {
        history.insert(JournalEntry(event: event), at: 0)
        history = Array(history.prefix(300))
    }
}

@MainActor
final class MobileStore: ObservableObject {
    private static let disk = DispatchQueue(label: "dingy.mobile.local", qos: .utility)
    @Published private(set) var data = WorkspaceFile()
    @Published private(set) var ready = false
    @Published private(set) var sending: UUID?
    @Published private(set) var problem: String?
    @Published private(set) var undo: WorkItem?
    private var generation = UUID()
    private(set) var connection: String?
    private var observation: AnyCancellable?
    private var tracking = false
    private var lastSnapshot = Date.distantPast
    private weak var session: Session?

    private static func url(_ id: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DingyLocal", isDirectory: true)
            .appendingPathComponent(PhonePush.tag(id) + ".json")
    }

#if DEBUG
    func preview() {
        reset()
        ready = true
    }
#endif

    func reset() {
        tracking = false
        observation = nil
        generation = UUID()
        ready = false
        connection = nil
        session = nil
        sending = nil
        undo = nil
        problem = nil
        lastSnapshot = .distantPast
        data = WorkspaceFile()
    }

    func erase(_ id: String) {
        if id == connection { reset() }
        let file = Self.url(id)
        Self.disk.async { try? FileManager.default.removeItem(at: file) }
    }

    func activate(_ id: String, session: Session) {
        reset()
        connection = id
        self.session = session
        let file = Self.url(id)
        let ticket = generation
        Self.disk.async {
            let stored = FileManager.default.fileExists(atPath: file.path)
                ? try? JSONDecoder().decode(WorkspaceFile.self, from: Data(contentsOf: file))
                : WorkspaceFile()
            DispatchQueue.main.async { [weak self] in
                guard let self, ticket == self.generation else { return }
                guard var stored else { self.problem = "Local files unavailable. Unlock and reconnect."; return }
                let before = stored.archive.count
                stored.archive.removeAll { !$0.valid(at: Date()) }
                self.data = stored
                self.ready = true
                if before != stored.archive.count { self.persist() }
                self.updateTracking()
                self.resume()
            }
        }
    }

    private func updateTracking() {
        let active = data.items.contains { $0.awaiting != nil }
        guard active != tracking else { return }
        tracking = active
        observation = nil
        if active {
            observation = session?.observeSurfaceUpdates { [weak self] current in
                if current.status == .live { self?.settle(current.state) }
            }
        }
    }

    func change(_ edit: (inout WorkspaceFile) -> Void) {
        guard ready else { return }
        edit(&data)
        updateTracking()
        persist()
    }

    private func persist(then completion: (() -> Void)? = nil) {
        guard ready, let connection else { return }
        let file = Self.url(connection)
        let snapshot = data
        let ticket = generation
        Self.disk.async {
            do {
                var root = file.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.complete])
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try root.setResourceValues(values)
                try JSONEncoder().encode(snapshot).write(to: file, options: [.atomic, .completeFileProtection])
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == ticket else { return }
                    self.problem = nil
                    completion?()
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == ticket else { return }
                    self.problem = "Local changes are in memory only. Unlock and retry."
                }
            }
        }
    }

    func draft(_ text: String, thread: String, connectionID: String?) {
        guard connectionID == connection, ready, data.drafts[thread] ?? "" != text else { return }
        change { $0.drafts[thread] = text.isEmpty ? nil : text }
    }

    func cache(thread: String, force: Bool = false) {
        guard ready, data.cacheEnabled, let session, session.status == .live,
              force || Date().timeIntervalSince(lastSnapshot) > 30,
              let chat = session.state.chat(forThread: thread),
              let entry = OfflineChat(chat: chat, messages: session.state.visibleTranscript(forThread: thread), now: Date()) else { return }
        lastSnapshot = Date()
        change {
            $0.archive.removeAll { $0.id == thread || !$0.valid(at: Date()) }
            $0.archive.insert(entry, at: 0)
            $0.archive = Array($0.archive.prefix(20))
        }
    }

    func move(_ item: WorkItem, to lane: WorkLane) {
        guard let i = data.items.firstIndex(of: item), item.awaiting == nil else { return }
        undo = item
        change {
            $0.items[i].lane = lane
            $0.items[i].completed = lane == .done ? Date() : nil
            $0.record("Moved task to " + lane.rawValue)
        }
    }

    func undoMove() {
        guard let undo, let i = data.items.firstIndex(where: { $0.id == undo.id && $0.awaiting == nil }) else { return }
        change { $0.items[i] = undo; $0.record("Undid board move") }
        self.undo = nil
    }

    @discardableResult
    func queue(chat: Chat, text: String, item: WorkItem? = nil) -> Bool {
        guard ready, data.outbox.count < 100, !text.isEmpty, text.utf8.count <= 65536,
              let session, session.connection?.id == connection else { return false }
        let entry = OutgoingText(chat: chat, text: text, workID: item?.id)
        if let item {
            guard session.status == .live, !session.state.pendingCardThreads.contains(chat.threadId), item.awaiting == nil, let i = data.items.firstIndex(of: item),
                  let project = data.projects.first(where: { $0.id == item.projectID }),
                  let bot = session.state.bot(forThread: chat.threadId), bot.id == chat.id, !Chat.bot(bot).busy,
                  item.next?.prompt(for: bot, project: project, previous: item.output) == text else { return false }
            undo = nil
            data.items[i].awaiting = PendingStep(id: entry.id, thread: chat.threadId, agent: chat.id)
            data.items[i].lane = .running
        } else if !data.queueEnabled { return false }
        updateTracking()
        data.outbox.append(entry)
        data.record("Queued for " + chat.name)
        persist { [weak self] in self?.drain() }
        return true
    }

    func cancel(_ entry: OutgoingText) {
        guard sending != entry.id else { return }
        change {
            $0.outbox.removeAll { $0.id == entry.id }
            if let i = $0.items.firstIndex(where: { $0.awaiting?.id == entry.id }) { $0.items[i].awaiting = nil }
            $0.record("Removed from outbox")
        }
    }

    func retry(_ entry: OutgoingText) {
        guard let i = data.outbox.firstIndex(of: entry) else { return }
        data.outbox[i].failed = false
        resume()
    }

    func resume() {
        guard ready, let session, session.status == .live else { return }
        if !data.outbox.isEmpty { persist { [weak self] in self?.drain() } }
        settle(session.state)
    }

    private func drain() {
        guard sending == nil, let session, let client = session.client, client.connection.id == connection,
              session.status == .live, let entry = data.outbox.first(where: { !$0.failed }) else { return }
        let ticket = generation
        sending = entry.id
        Task {
            defer {
                if ticket == generation {
                    sending = nil
                    resume()
                }
            }
            do {
                guard ticket == generation, session.status == .live, let destination = entry.destination(in: session.state) else { throw APIError.badURL }
                if let workID = entry.workID {
                    guard let item = data.items.first(where: { $0.id == workID && $0.awaiting?.id == entry.id }),
                          let project = data.projects.first(where: { $0.id == item.projectID }),
                          let bot = session.state.bot(forThread: entry.thread),
                          item.next?.prompt(for: bot, project: project, previous: item.output) == entry.text
                    else { throw APIError.badURL }
                }
                let receipt = try await client.send(text: entry.text, to: destination, sendId: entry.id.uuidString)
                guard ticket == generation else { return }
                session.rememberQueuedSend(from: receipt, text: entry.text)
                change {
                    $0.outbox.removeAll { $0.id == entry.id }
                    $0.record((receipt.queued == true ? "Queued by server · " : "Accepted by server · ") + entry.owner)
                }
            } catch {
                guard ticket == generation, let i = data.outbox.firstIndex(of: entry) else { return }
                change { $0.outbox[i].failed = true; $0.record("Send unconfirmed · " + entry.owner) }
            }
        }
    }

    private func settle(_ state: CompanionState) {
        guard tracking else { return }
        for (i, item) in data.items.enumerated() {
            guard let pending = item.awaiting, !data.outbox.contains(where: { $0.id == pending.id }),
                  let bot = state.bot(forThread: pending.thread), bot.id == pending.agent,
                  !Chat.bot(bot).busy, !state.pendingCardThreads.contains(pending.thread),
                  let answer = pending.result(in: state.visibleTranscript(forThread: pending.thread)) else { continue }
            change {
                $0.items[i].finish(output: answer)
                $0.record("Finished step \(item.index + 1) · " + bot.name)
            }
        }
    }
}
