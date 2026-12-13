import CoreData
import XCTest
@testable import Greenhouse

/// Answers requests from a script instead of the network, and keeps what was sent.
final class FakeTransport: AssistantTransport {
    enum Response {
        case json(Int, JSONValue)
        case failure(Error)
    }

    var responses: [Response]
    private(set) var requests: [URLRequest] = []
    /// Runs on the main actor while a request is in flight, before its reply
    /// comes back (to change the household mid-conversation).
    var whileSending: (@MainActor () -> Void)?

    init(_ responses: [Response] = []) { self.responses = responses }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        if let whileSending {
            self.whileSending = nil
            await MainActor.run { whileSending() }
        }
        guard !responses.isEmpty else {
            XCTFail("unexpected request")
            throw URLError(.badServerResponse)
        }
        switch responses.removeFirst() {
        case .json(let status, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            return (try JSONEncoder().encode(body), response)
        case .failure(let error):
            throw error
        }
    }

    var bodies: [JSONValue] {
        requests.map { try! JSONDecoder().decode(JSONValue.self, from: $0.httpBody!) }
    }

    /// The messages array of the `index`th request.
    func messages(_ index: Int) -> [JSONValue] { bodies[index]["messages"]?.array ?? [] }

    static func reply(_ content: [JSONValue], stop: String = "end_turn") -> Response {
        .json(200, ["content": .array(content), "stop_reason": .string(stop), "model": "claude-haiku-5-5"])
    }

    static func text(_ text: String) -> Response { reply([["type": "text", "text": .string(text)]]) }
}

func toolUse(_ id: String, _ name: String, _ input: JSONValue) -> JSONValue {
    ["type": "tool_use", "id": .string(id), "name": .string(name), "input": input]
}

/// The chat loop: sending, friendly failures, read tools, and the write-tool
/// seam (card → precheck → apply → reschedule → results, or Cancel).
@MainActor
final class AssistantSessionTests: XCTestCase {
    private let now = day(2026, 12, 2)
    private let me = "Pat Fakename"
    private let config = AssistantConfig(baseURL: URL(string: "https://assistant.example.invalid"), token: "test-token")

    private var store: TestStore!
    private var transport: FakeTransport!
    private var defaults: UserDefaults!
    private var reschedules = 0

    override func setUp() async throws {
        store = TestStore()
        transport = FakeTransport()
        defaults = UserDefaults(suiteName: "AssistantSessionTests.\(UUID().uuidString)")!
        defaults.set(me, forKey: SettingsKey.myName)
        reschedules = 0
    }

    private func session(handlers: [WriteToolHandler] = [], config: AssistantConfig? = nil) -> AssistantSession {
        AssistantSession(config: config ?? self.config, transport: transport, persistence: store.persistence, defaults: defaults,
                         writeHandlers: handlers, reschedule: { [weak self] in self?.reschedules += 1 }, now: { [now] in now })
    }

    private func logCount() -> Int {
        (try? store.context.count(for: NSFetchRequest<CareLog>(entityName: "CareLog"))) ?? -1
    }

    private func objectCount() -> Int {
        ["Plant", "CareTask", "CareLog", "Project", "ProjectItem"].reduce(0) { total, entity in
            total + ((try? store.context.count(for: NSFetchRequest<NSManagedObject>(entityName: entity))) ?? 0)
        }
    }

    /// A stand-in write tool built only from the seam: marks tasks done through
    /// CareSchedule, skipping one that's already done today.
    private var fakeMark: WriteToolHandler {
        WriteToolHandler(name: "fake_mark") { input, refs, context in
            try input.requiredStringArray("task_refs").map { ref in
                let task = try refs.requireTask(ref, in: context.context)
                return ProposedChange(
                    title: "\(task.title): mark done",
                    detail: "Logged as you",
                    kind: .done,
                    precheck: { live in
                        CareSchedule.canUndoDone(task, now: live.now, calendar: live.calendar) ? "already done today" : nil
                    },
                    apply: { live in
                        CareSchedule.markDone(task, by: live.myName, at: live.now, household: live.household,
                                              context: live.context, persistence: live.persistence)
                        return "applied"
                    }
                )
            }
        }
    }

    private func toolResults(in message: JSONValue?) -> [String: JSONValue] {
        var results: [String: JSONValue] = [:]
        for block in message?["content"]?.array ?? [] where block["type"] == "tool_result" {
            results[block["tool_use_id"]?.string ?? ""] = block
        }
        return results
    }

    // MARK: Sending

    func testSendsTextAndShowsReply() async {
        store.plant(nickname: "Bean", acquired: now)
        transport.responses = [FakeTransport.text("Bean is fine until next week.")]
        let session = session()
        session.draft = "  Does Bean need water?  "
        await session.send()

        XCTAssertEqual(session.entries.map(\.kind), [.user("Does Bean need water?"), .assistant("Bean is fine until next week.")])
        XCTAssertEqual(session.draft, "")
        XCTAssertNil(session.notice)
        let body = transport.bodies[0]
        XCTAssertEqual(body["model"], "haiku")
        XCTAssertEqual(body["snapshot"]?["plants"]?.array?.first?["ref"], "p1")
        XCTAssertEqual(transport.messages(0), [["role": "user", "content": "Does Bean need water?"]])
        XCTAssertEqual(session.messages.count, 2)
    }

    func testUsesTheChosenModel() async {
        store.plant(nickname: "Bean", acquired: now)
        defaults.set(AssistantModel.sonnet.rawValue, forKey: AssistantKey.model)
        transport.responses = [FakeTransport.text("Hi.")]
        let session = session()
        session.draft = "Hi"
        await session.send()
        XCTAssertEqual(transport.bodies[0]["model"], "sonnet")
    }

    // MARK: #53 AC3: friendly failures keep the text and change nothing

    func testTappedOutKeepsTextAndChangesNothing() async {
        store.plant(nickname: "Bean", acquired: day(2026, 11, 20))
        let before = objectCount()
        transport.responses = [.json(503, ["code": "ai_unavailable"])]
        let session = session(handlers: [fakeMark])
        session.draft = "Mark Bean watered"
        await session.send()

        XCTAssertEqual(session.notice, AssistantError.unavailable.friendlyLine)
        XCTAssertTrue(session.notice!.contains("tapped out"))
        XCTAssertEqual(session.draft, "Mark Bean watered")
        XCTAssertEqual(session.entries, [])
        XCTAssertEqual(session.messages, [])
        XCTAssertFalse(session.isWorking)
        XCTAssertFalse(store.context.hasChanges)
        XCTAssertEqual(objectCount(), before)
        XCTAssertEqual(reschedules, 0)
    }

    func testOfflineKeepsTextAndChangesNothing() async {
        store.plant(nickname: "Bean", acquired: day(2026, 11, 20))
        let before = objectCount()
        transport.responses = [.failure(URLError(.notConnectedToInternet))]
        let session = session(handlers: [fakeMark])
        session.draft = "Mark Bean watered"
        await session.send()

        XCTAssertEqual(session.notice, AssistantError.offline.friendlyLine)
        XCTAssertTrue(session.notice!.contains("offline"))
        XCTAssertEqual(session.draft, "Mark Bean watered")
        XCTAssertEqual(session.entries, [])
        XCTAssertEqual(session.messages, [])
        XCTAssertFalse(store.context.hasChanges)
        XCTAssertEqual(objectCount(), before)
    }

    func testRateLimitedAndRefusedLines() async {
        store.plant(nickname: "Bean", acquired: now)
        transport.responses = [.json(429, ["code": "rate_limited"]), .json(422, ["code": "refused"])]
        let session = session()
        session.draft = "One"
        await session.send()
        XCTAssertEqual(session.notice, AssistantError.rateLimited.friendlyLine)
        XCTAssertTrue(session.notice!.hasPrefix("Slow down a sec"))
        await session.send()
        XCTAssertEqual(session.notice, AssistantError.refused.friendlyLine)
        XCTAssertEqual(session.draft, "One")
    }

    func testNotSetUpSendsNothing() async {
        store.plant(nickname: "Bean", acquired: now)
        let session = session(config: AssistantConfig(baseURL: URL(string: "https://assistant.example.invalid"), token: ""))
        XCTAssertFalse(session.isSetUp)
        session.draft = "Hello"
        await session.send()
        XCTAssertEqual(session.notice, AssistantError.notConfigured.friendlyLine)
        XCTAssertEqual(session.draft, "Hello")
        XCTAssertTrue(transport.requests.isEmpty)
    }

    // MARK: Read tools and bad calls

    func testReadToolRunsRightAway() async {
        let bean = store.plant(nickname: "Bean", acquired: day(2026, 11, 1))
        CareSchedule.markDone(bean.wateringTask!, by: me, at: day(2026, 11, 28), household: store.household,
                              context: store.context, persistence: store.persistence)
        store.save()
        transport.responses = [
            FakeTransport.reply([toolUse("tu1", "care_history", ["plant_ref": "p1"])], stop: "tool_use"),
            FakeTransport.text("You watered Bean on the 28th."),
        ]
        let session = session()
        session.draft = "When did I water Bean?"
        await session.send()

        XCTAssertEqual(transport.requests.count, 2)
        let result = toolResults(in: transport.messages(1).last)["tu1"]
        XCTAssertNil(result?["is_error"])
        XCTAssertTrue(result?["content"]?.string?.contains("2026-11-28") == true)
        XCTAssertEqual(session.entries.last?.kind, .assistant("You watered Bean on the 28th."))
        XCTAssertNil(session.pendingCardID)
    }

    func testUnknownRefAndUnknownToolAreErrorResults() async {
        store.plant(nickname: "Bean", acquired: now)
        transport.responses = [
            FakeTransport.reply([
                toolUse("tu1", "fake_mark", ["task_refs": ["t99"]]),
                toolUse("tu2", "launch_rockets", [:]),
                toolUse("tu3", "fake_mark", ["task_refs": "t1"]),
            ], stop: "tool_use"),
            FakeTransport.text("Sorry, I couldn't find that one."),
        ]
        let session = session(handlers: [fakeMark])
        session.draft = "Water the mystery plant"
        await session.send()

        // No card: every call failed, so the errors went straight back.
        XCTAssertNil(session.pendingCardID)
        XCTAssertEqual(transport.requests.count, 2)
        let results = toolResults(in: transport.messages(1).last)
        XCTAssertEqual(results["tu1"]?["is_error"], true)
        XCTAssertTrue(results["tu1"]?["content"]?.string?.contains("t99") == true)
        XCTAssertEqual(results["tu2"]?["is_error"], true)
        XCTAssertTrue(results["tu2"]?["content"]?.string?.contains("launch_rockets") == true)
        XCTAssertEqual(results["tu3"]?["is_error"], true)
        XCTAssertEqual(logCount(), 0)
    }

    // MARK: The write-tool seam

    /// Three changes from two calls in one turn, plus a read: one card.
    private func proposeThree(_ session: AssistantSession) async -> [Plant] {
        let plants = ["Alpha", "Beta", "Gamma"].map { store.plant(nickname: $0, acquired: day(2026, 11, 20)) }
        transport.responses = [
            FakeTransport.reply([
                ["type": "thinking", "thinking": "", "signature": "sig-abc"],
                ["type": "text", "text": "I'll log those."],
                toolUse("tu0", "care_history", ["plant_ref": "p1"]),
                toolUse("tu1", "fake_mark", ["task_refs": ["t1", "t2"]]),
                toolUse("tu2", "fake_mark", ["task_refs": ["t3"]]),
            ], stop: "tool_use"),
        ]
        session.draft = "I watered everything"
        await session.send()
        return plants
    }

    func testApplyAllPrechecksAppliesReschedulesAndReports() async throws {
        let session = session(handlers: [fakeMark])
        let plants = await proposeThree(session)

        // One card, waiting. Nothing has changed yet.
        XCTAssertEqual(transport.requests.count, 1)
        let cardID = try XCTUnwrap(session.pendingCardID)
        guard case .card(let card) = session.entries.last?.kind else { return XCTFail("no card") }
        XCTAssertEqual(session.entries.last?.id, cardID)
        XCTAssertEqual(card.rows.map(\.title), ["Water Alpha: mark done", "Water Beta: mark done", "Water Gamma: mark done"])
        XCTAssertEqual(card.rows.map(\.kind), [.done, .done, .done], "the card rows carry each change's kind")
        XCTAssertEqual(card.confirmTitle, "Apply all")
        XCTAssertNil(card.outcome)
        XCTAssertEqual(logCount(), 0)
        XCTAssertEqual(reschedules, 0)
        XCTAssertFalse(session.canSend)

        // The other phone logs Beta before the user taps Apply all.
        CareSchedule.markDone(plants[1].wateringTask!, by: "Robin Testerly", at: now, household: store.household,
                              context: store.context, persistence: store.persistence)
        store.save()

        transport.responses = [FakeTransport.text("Done. Beta was already watered today.")]
        await session.confirm()

        XCTAssertEqual(reschedules, 1)
        XCTAssertFalse(store.context.hasChanges, "changes are saved")
        XCTAssertEqual(plants[0].wateringTask?.lastLog?.doneBy, me)
        XCTAssertEqual(plants[1].wateringTask?.logs?.count, 1, "skipped, not logged twice")
        XCTAssertEqual(plants[2].wateringTask?.lastLog?.doneBy, me)

        let sent = transport.messages(1)
        XCTAssertEqual(sent.count, 3)
        // The model's turn goes back exactly as it came, thinking block included.
        XCTAssertEqual(sent[1]["content"], FakeTransportReplyContent.three)
        let resultsMessage = sent[2]
        XCTAssertEqual(resultsMessage["role"], "user")
        XCTAssertEqual(resultsMessage["content"]?.array?.compactMap { $0["tool_use_id"]?.string }, ["tu0", "tu1", "tu2"])
        let results = toolResults(in: resultsMessage)
        XCTAssertNil(results["tu0"]?["is_error"])
        XCTAssertEqual(results["tu1"]?["content"], "Water Alpha: mark done: applied\nWater Beta: mark done: skipped: already done today")
        XCTAssertEqual(results["tu2"]?["content"], "applied")

        guard case .card(let done) = session.entries.first(where: { $0.id == cardID })?.kind else { return XCTFail("card gone") }
        XCTAssertEqual(done.outcome, .applied(count: 2, skipped: ["Water Beta: mark done: already done today"]))
        XCTAssertNil(session.pendingCardID)
        XCTAssertEqual(session.entries.last?.kind, .assistant("Done. Beta was already watered today."))
        XCTAssertEqual(session.messages.count, 4)
    }

    func testCancelDeclinesEveryChange() async throws {
        let session = session(handlers: [fakeMark])
        _ = await proposeThree(session)
        let cardID = try XCTUnwrap(session.pendingCardID)

        transport.responses = [FakeTransport.text("No problem, nothing changed.")]
        await session.cancel()

        XCTAssertEqual(logCount(), 0)
        XCTAssertEqual(reschedules, 0)
        let results = toolResults(in: transport.messages(1).last)
        XCTAssertNil(results["tu0"]?["is_error"], "the read still answers")
        XCTAssertEqual(results["tu1"]?["content"], "User declined.")
        XCTAssertEqual(results["tu2"]?["content"], "User declined.")
        guard case .card(let card) = session.entries.first(where: { $0.id == cardID })?.kind else { return XCTFail("card gone") }
        XCTAssertEqual(card.outcome, .declined)
        XCTAssertEqual(session.entries.last?.kind, .assistant("No problem, nothing changed."))
    }

    func testOneChangeSaysDoIt() async throws {
        store.plant(nickname: "Alpha", acquired: day(2026, 11, 20))
        transport.responses = [FakeTransport.reply([toolUse("tu1", "fake_mark", ["task_refs": ["t1"]])], stop: "tool_use")]
        let session = session(handlers: [fakeMark])
        session.draft = "Watered Alpha"
        await session.send()
        guard case .card(let card) = session.entries.last?.kind else { return XCTFail("no card") }
        XCTAssertEqual(card.confirmTitle, "Do it")
    }

    func testFailedResultsSendKeepsResultsForNextMessage() async throws {
        let session = session(handlers: [fakeMark])
        _ = await proposeThree(session)
        transport.responses = [.json(503, ["code": "ai_unavailable"])]
        await session.confirm()
        XCTAssertEqual(session.notice, AssistantError.unavailable.friendlyLine)
        XCTAssertEqual(logCount(), 3, "the user said yes, so the changes stand")

        transport.responses = [FakeTransport.text("All logged.")]
        session.draft = "Did that work?"
        await session.send()
        let sent = transport.messages(2)
        XCTAssertEqual(sent.count, 4)
        XCTAssertEqual(sent[2]["content"]?.array?.first?["type"], "tool_result")
        XCTAssertEqual(sent[3], ["role": "user", "content": "Did that work?"])
    }

    // MARK: History rules (Worker contract)

    func testToolRoundsStopAtTheCap() async {
        store.plant(nickname: "Bean", acquired: now)
        let round = FakeTransport.reply([toolUse("tu", "care_history", ["plant_ref": "p1"])], stop: "tool_use")
        transport.responses = Array(repeating: round, count: AssistantSession.maxToolRounds + 1)
        let session = session()
        session.draft = "Dig deep"
        await session.send()

        XCTAssertEqual(transport.requests.count, AssistantSession.maxToolRounds + 1)
        let last = transport.messages(AssistantSession.maxToolRounds)
        XCTAssertEqual(last.filter { $0["role"] == "assistant" }.count, AssistantSession.maxToolRounds,
                       "never more rounds than the Worker allows")
        XCTAssertEqual(session.notice, "That took too many steps. Try asking a simpler way.")
        XCTAssertEqual(session.messages, [], "the unfinished round is dropped, so the history stays valid")
    }

    func testHouseholdGoneMidLoopDropsTheUnansweredRound() async {
        store.plant(nickname: "Bean", acquired: now)
        transport.responses = [FakeTransport.reply([toolUse("tu1", "care_history", ["plant_ref": "p1"])], stop: "tool_use")]
        transport.whileSending = { [store] in
            store!.context.delete(store!.household)
            store!.save()
        }
        let session = session()
        session.draft = "How's Bean?"
        await session.send()

        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(session.messages, [], "no tool_use is left without results")
        XCTAssertEqual(session.notice, AssistantSession.noHouseholdLine)
        XCTAssertNil(session.pendingCardID)
        XCTAssertFalse(session.isWorking)

        // Not stuck: with a household back, the next send carries a valid history.
        store.persistence.createHousehold(name: "Again", in: store.context)
        transport.responses = [FakeTransport.text("Hello again.")]
        session.draft = "Still there?"
        await session.send()
        XCTAssertEqual(transport.messages(1), [["role": "user", "content": "Still there?"]])
        XCTAssertEqual(session.entries.last?.kind, .assistant("Hello again."))
        XCTAssertNil(session.notice)
    }

    func testEmptyAssistantTurnIsNotKept() async {
        store.plant(nickname: "Bean", acquired: now)
        transport.responses = [FakeTransport.reply([]), FakeTransport.text("Here you go.")]
        let session = session()
        session.draft = "First"
        await session.send()
        XCTAssertEqual(session.messages, [["role": "user", "content": "First"]])
        XCTAssertNil(session.notice)

        session.draft = "Second"
        await session.send()
        let sent = transport.messages(1)
        XCTAssertFalse(sent.contains { $0["role"] == "assistant" && $0["content"]?.array?.isEmpty == true })
        XCTAssertEqual(sent.last, ["role": "user", "content": "Second"])
    }

    func testAnyOtherStopReasonIsAFinishedTurn() async {
        store.plant(nickname: "Bean", acquired: now)
        transport.responses = [
            FakeTransport.reply([["type": "text", "text": "Stopped here"]], stop: "stop_sequence"),
            FakeTransport.reply([["type": "text", "text": "Cut off mid"]], stop: "max_tokens"),
            FakeTransport.reply([["type": "text", "text": "Something new"]], stop: "brand_new_reason"),
            // A tool call cut off by max_tokens isn't run, and isn't kept without results.
            FakeTransport.reply([["type": "text", "text": "Let me"], toolUse("tu9", "care_history", ["plant_ref": "p1"])], stop: "max_tokens"),
        ]
        let session = session()
        for text in ["a", "b", "c", "d"] {
            session.draft = text
            await session.send()
        }
        XCTAssertEqual(transport.requests.count, 4)
        let shown = session.entries.compactMap { entry -> String? in
            guard case .assistant(let text) = entry.kind else { return nil }
            return text
        }
        XCTAssertEqual(shown, ["Stopped here", "Cut off mid", "Something new", "Let me"])
        XCTAssertNil(session.pendingCardID)
        XCTAssertEqual(session.messages.map { $0["role"]?.string }, ["user", "assistant", "user", "assistant", "user", "assistant", "user"])
    }

    func testWindowStartsAtTypedUserMessage() {
        // user text, then rounds of assistant tool_use / user tool_result, repeated.
        var history: [JSONValue] = []
        for turn in 0..<8 {
            history.append(["role": "user", "content": .string("question \(turn)")])
            for round in 0..<2 {
                history.append(["role": "assistant", "content": [toolUse("t\(turn)\(round)", "care_history", ["plant_ref": "p1"])]])
                history.append(["role": "user", "content": [["type": "tool_result", "tool_use_id": .string("t\(turn)\(round)"), "content": "{}"]]])
            }
            history.append(["role": "assistant", "content": [["type": "text", "text": "answer"]]])
        }
        XCTAssertEqual(history.count, 48)
        let window = AssistantSession.window(history)
        XCTAssertLessThanOrEqual(window.count, AssistantSession.maxMessages)
        XCTAssertTrue(AssistantSession.isUserText(window[0]), "starts on something typed, never an orphan tool_result")
        XCTAssertEqual(window.last, history.last)
        XCTAssertEqual(window, Array(history.suffix(window.count)))
        XCTAssertEqual(AssistantSession.window(Array(history.prefix(12))).count, 12, "short histories go whole")
    }

    func testLongConversationSendsTrimmedValidHistory() async {
        store.plant(nickname: "Bean", acquired: now)
        let session = session()
        for index in 0..<25 {
            transport.responses = [FakeTransport.text("answer \(index)")]
            session.draft = "question \(index)"
            await session.send()
        }
        let sent = transport.messages(24)
        XCTAssertLessThanOrEqual(sent.count, AssistantSession.maxMessages)
        XCTAssertEqual(sent.first?["role"], "user")
        XCTAssertTrue(AssistantSession.isUserText(sent.first!))
        XCTAssertEqual(sent.last, ["role": "user", "content": "question 24"])
        XCTAssertEqual(session.messages.count, 50, "the full history is kept on the phone")
    }
}

/// The content of `proposeThree`'s reply, to check it goes back unchanged.
enum FakeTransportReplyContent {
    static let three: JSONValue = [
        ["type": "thinking", "thinking": "", "signature": "sig-abc"],
        ["type": "text", "text": "I'll log those."],
        toolUse("tu0", "care_history", ["plant_ref": "p1"]),
        toolUse("tu1", "fake_mark", ["task_refs": ["t1", "t2"]]),
        toolUse("tu2", "fake_mark", ["task_refs": ["t3"]]),
    ]
}
