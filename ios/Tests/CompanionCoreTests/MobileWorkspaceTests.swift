import XCTest
@testable import CompanionCore

final class MobileWorkspaceTests: XCTestCase {
    private func bot() throws -> Bot {
        try JSONDecoder().decode(Bot.self, from: Data("""
        {"id":"one","threadId":"task","name":"Scout","title":"Researcher","description":"",
        "notifications":true,"color":"green","unread":false,"modelSelection":{"instanceId":"engine","model":"default"},"createdAt":1}
        """.utf8))
    }

    func testDefaultDenyAndSeparateForwardingGrants() throws {
        var project = WorkProject()
        project.notes = "restricted"
        let agent = try bot()
        var step = WorkStep()
        step.instructions = "Research"
        XCTAssertNil(step.recipient(in: project, bots: [agent]))
        project.access[agent.id, default: ProjectAccess()].assign = true
        XCTAssertEqual(step.prompt(for: agent, project: project, previous: "private"), "Research")
        step.forward = true
        XCTAssertNil(step.prompt(for: agent, project: project, previous: "private"))
        project.access[agent.id]?.receiveOutput = true
        let sent = try XCTUnwrap(step.prompt(for: agent, project: project, previous: "private"))
        XCTAssertTrue(sent.contains("private"))
        XCTAssertFalse(sent.contains("restricted"))
        project.access[agent.id]?.readNotes = true
        XCTAssertTrue(step.prompt(for: agent, project: project, previous: "ok")!.contains("restricted"))
    }

    func testFailedSendOnlyBlocksItsOwnConversation() throws {
        let first = try bot()
        var second = first
        second.id = "two"
        second.threadId = "other"
        var a = OutgoingText(chat: .bot(first), text: "first")
        a.failed = true
        let b = OutgoingText(chat: .bot(first), text: "second")
        let c = OutgoingText(chat: .bot(second), text: "independent")
        XCTAssertNil([a, b].nextDeliverable)
        XCTAssertEqual([a, b, c].nextDeliverable, c)
        a.failed = false
        XCTAssertEqual([a, b, c].nextDeliverable, a)
    }

    func testConditionsAndCompletion() {
        var item = WorkItem(projectID: UUID())
        var conditional = WorkStep()
        conditional.condition = "retry"
        item.steps.append(conditional)
        var failed = item
        failed.finish(output: "please RETRY")
        XCTAssertEqual(failed.index, 1)
        XCTAssertNil(failed.completed)
        item.finish(output: "ok")
        XCTAssertEqual(item.lane, .done)
        XCTAssertNil(item.next)
    }

    func testCacheAndCorrelation() throws {
        let pending = PendingStep(id: UUID(), thread: "task", agent: "one")
        var request = Message(id: "q", role: .user, kind: .text, at: 1)
        request.sendId = pending.id.uuidString
        request.text = "request"
        var other = request
        other.sendId = "another"
        other.text = "different request"
        var reply = Message(id: "r", role: .bot, kind: .text, at: 2)
        reply.text = "result"
        XCTAssertNil(pending.result(in: [request, other, reply]))
        XCTAssertEqual(pending.result(in: [request, reply]), "result")
        other.kind = .secret
        let now = Date()
        let cache = try XCTUnwrap(OfflineChat(chat: .bot(try bot()), messages: [other, reply], now: now))
        XCTAssertEqual(cache.lines, ["Scout\nresult"])
        XCTAssertFalse(cache.valid(at: now.addingTimeInterval(86400)))
    }

    func testOfflineRetryFreezesDestination() throws {
        var agent = try bot()
        var state = CompanionState()
        state.bots = [agent]
        let queued = OutgoingText(chat: .bot(agent), text: "hello")
        let saved = try JSONDecoder().decode(OutgoingText.self, from: JSONEncoder().encode(queued))
        XCTAssertEqual(saved.id, queued.id)
        XCTAssertEqual(saved.destination(in: state), Chat.bot(agent).destination)
        agent.threadId = "other"
        state.bots = [agent]
        XCTAssertNil(saved.destination(in: state))
    }

    func testWorkflowCannotResumeOnAnUnreviewedModel() throws {
        var agent = try bot()
        var state = CompanionState()
        state.bots = [agent]
        let queued = OutgoingText(chat: .bot(agent), text: "work", workID: UUID())
        let saved = try JSONDecoder().decode(OutgoingText.self, from: JSONEncoder().encode(queued))
        XCTAssertNotNil(saved.destination(in: state))
        agent.modelSelection.model = "replacement"
        state.bots = [agent]
        XCTAssertNil(saved.destination(in: state))
    }

    func testRoutingAndCapabilities() throws {
        let agent = try bot()
        var provider = Instance(instanceId: "engine", driverKind: "test", snapshot: .init(state: "available", authenticated: true),
            models: .init(default: "default", options: [.init(id: "mini", label: "Mini"), .init(id: "reason", label: "Reason")]))
        var step = WorkStep()
        step.instructions = "Summarize"
        XCTAssertEqual(step.suggestion(for: agent, instances: [provider])?.model, "mini")
        step.instructions = "Debug code"
        XCTAssertEqual(step.suggestion(for: agent, instances: [provider])?.model, "reason")
        step.instructions = "Open browser"
        XCTAssertNil(step.suggestion(for: agent, instances: [provider]))
        provider.capabilities = .init(computerMcp: true)
        XCTAssertNotNil(step.suggestion(for: agent, instances: [provider]))
        provider.snapshot.authenticated = false
        XCTAssertNil(step.suggestion(for: agent, instances: [provider]))
    }

    func testRemoteAlertsAndCadence() {
        let body: [String: Any] = ["v": 1, "threadId": "t1", "botId": "b1", "pairing": "abc"]
        XCTAssertEqual(PhoneAlert(payload: ["aps": [:], "body": body])?.target.threadId, "t1")
        XCTAssertNil(PhoneAlert(payload: ["aps": [:], "body": ["v": 2]]))
        XCTAssertNil(PhoneAlert(payload: ["botId": "b1", "pairing": "abc", "threadId": "../bad"]))
        let cadence = StreamCadence()
        cadence.update(busy: 9, screens: false, saving: false)
        XCTAssertEqual(cadence.nanoseconds, 160_000_000)
        cadence.update(busy: 0, screens: false, saving: true)
        XCTAssertEqual(cadence.nanoseconds, 250_000_000)
        cadence.update(busy: 9, screens: true, saving: false)
        XCTAssertEqual(cadence.nanoseconds, 50_000_000)
    }
}
