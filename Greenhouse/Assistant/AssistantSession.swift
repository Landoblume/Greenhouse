import CoreData
import Foundation
import UIKit

/// The assistant conversation: one per app launch, shared by every way into
/// the chat.
///
/// The loop: the user's text goes to the Worker with a fresh household
/// snapshot. When the model asks for tools, read tools run right away and the
/// results go straight back. Write tools from one turn are gathered into one
/// confirm card and nothing changes until **Do it / Apply all**: then each row
/// is prechecked against live data (skips are reported), applied through the
/// domain code, saved, notifications are rescheduled, and the results go back.
/// **Cancel** tells the model every change was declined.
@MainActor
final class AssistantSession: ObservableObject {
    static let shared = AssistantSession()

    /// The Worker turns away more than this many tool rounds since the user's
    /// last message; the app stops one short of that.
    nonisolated static let maxToolRounds = 8
    /// The Worker turns away more messages than this; older ones are left out.
    nonisolated static let maxMessages = 40
    nonisolated static let noHouseholdLine = "Set up your greenhouse first, then ask away."

    // MARK: What the chat shows

    struct Entry: Identifiable, Equatable {
        enum Kind: Equatable {
            case user(String, thumbnail: UIImage? = nil)
            case assistant(String)
            case card(Card)
        }

        let id: UUID
        var kind: Kind

        init(id: UUID = UUID(), _ kind: Kind) {
            self.id = id
            self.kind = kind
        }
    }

    /// A confirm card: the rows the model proposed, and how it ended.
    struct Card: Equatable {
        struct Row: Identifiable, Equatable {
            let id: UUID
            let title: String
            let detail: String?
            let destructive: Bool
            let warning: String?
            /// Which symbol and color the row wears.
            var kind: ChangeKind = .generic
        }

        enum Outcome: Equatable {
            /// `skipped` holds "row title: why" for each row that was skipped.
            case applied(count: Int, skipped: [String])
            case declined
        }

        var rows: [Row]
        /// Nil while it waits for Do it / Cancel.
        var outcome: Outcome?

        /// "Do it" for one change, "Apply all" for several.
        var confirmTitle: String { rows.count == 1 ? "Do it" : "Apply all" }
    }

    @Published private(set) var entries: [Entry] = []
    /// The text field. Kept when a send fails, so nothing typed is lost.
    @Published var draft = ""
    @Published private(set) var isWorking = false
    /// A one-line note under the conversation: offline, tapped out, not set up.
    @Published private(set) var notice: String?
    /// The card waiting for an answer, if any.
    @Published private(set) var pendingCardID: UUID?

    /// The conversation as the Worker sees it: the model's turns exactly as
    /// they came back, append-only.
    private(set) var messages: [JSONValue] = []
    let refs = RefTable()

    private var pending: PendingBatch?

    // MARK: Dependencies

    let config: AssistantConfig
    private let client: AssistantClient
    private let persistence: Persistence
    private let defaults: UserDefaults
    private let writeHandlers: [String: WriteToolHandler]
    private let readHandlers: [String: ReadToolHandler]
    private let reschedule: () -> Void
    private let now: () -> Date
    private let calendar: Calendar

    init(
        config: AssistantConfig = .fromBundle(),
        transport: AssistantTransport = URLSessionTransport(),
        persistence: Persistence = .shared,
        defaults: UserDefaults = .standard,
        writeHandlers: [WriteToolHandler] = CareTools.handlers + ProjectTools.handlers + NoteTools.writeHandlers,
        readHandlers: [ReadToolHandler] = ReadTools.handlers + NoteTools.readHandlers,
        reschedule: @escaping () -> Void = { NotificationPlanner.reschedule() },
        now: @escaping () -> Date = { .now },
        calendar: Calendar = .current
    ) {
        self.config = config
        self.client = AssistantClient(config: config, transport: transport, deviceID: AssistantConfig.deviceID(in: defaults))
        self.persistence = persistence
        self.defaults = defaults
        self.writeHandlers = Dictionary(writeHandlers.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        self.readHandlers = Dictionary(readHandlers.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        self.reschedule = reschedule
        self.now = now
        self.calendar = calendar
    }

    var isSetUp: Bool { config.isConfigured }

    @Published var pendingPhoto: PhotoAttachment?

    func stage(photo: Data, plantName: String?) {
        stage(image: UIImage(data: photo), plantName: plantName)
    }

    func stage(image: UIImage?, plantName: String? = nil) {
        pendingPhoto = image.flatMap { PhotoAttachment(image: $0, plantName: plantName) }
        notice = pendingPhoto == nil ? "Couldn't read that photo. Try another one." : nil
    }

    var canSend: Bool {
        !isWorking && pending == nil && (pendingPhoto != nil || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    // MARK: Sending

    func send() async {
        guard canSend else { return }
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = typed.isEmpty ? "What do you see?" : typed
        let photo = pendingPhoto
        guard config.isConfigured else {
            notice = AssistantError.notConfigured.friendlyLine
            return
        }
        guard makeContext() != nil else {
            notice = Self.noHouseholdLine
            return
        }
        notice = nil
        isWorking = true
        defer { isWorking = false }

        let entry = Entry(.user(text, thumbnail: photo?.thumbnail))
        pendingPhoto = nil
        entries.append(entry)
        draft = ""
        let message: JSONValue = ["role": "user", "content": photo?.content(text: text) ?? .string(text)]
        do {
            let reply = try await request(messages + [message])
            messages.append(message)
            await handle(reply)
        } catch {
            // Nothing was added to the conversation: the text goes back in the field.
            entries.removeAll { $0.id == entry.id }
            if pendingPhoto == nil { pendingPhoto = photo }
            if !typed.isEmpty { draft = draft.isEmpty ? typed : typed + " " + draft }
            notice = Self.friendlyLine(for: error)
        }
    }

    /// Do it / Apply all on the waiting card.
    func confirm() async {
        guard let batch = pending, !isWorking, let context = makeContext() else { return }
        pending = nil
        pendingCardID = nil
        isWorking = true
        defer { isWorking = false }

        var results = batch.results
        var lines: [String: [String]] = [:]
        var applied = 0
        var skipped: [String] = []
        for row in batch.rows {
            let line: String
            if let reason = row.change.precheck(context) {
                line = "skipped: \(reason)"
                skipped.append("\(row.change.title): \(reason)")
            } else {
                line = row.change.apply(context)
                applied += 1
            }
            let label = batch.rowCount(for: row.toolUseID) > 1 ? "\(row.change.title): " : ""
            lines[row.toolUseID, default: []].append(label + line)
        }
        // All writes share one save. A rollback invalidates every proposed success.
        guard context.persistence.save(context.context) else {
            for id in lines.keys {
                results[id] = .error("Couldn't save the changes. Nothing was applied.")
            }
            setOutcome(.declined, on: batch.cardID)
            await sendResults(batch.toolUses, results)
            return
        }
        if applied > 0 { reschedule() }
        for (id, texts) in lines { results[id] = .text(texts.joined(separator: "\n")) }
        setOutcome(.applied(count: applied, skipped: skipped), on: batch.cardID)
        await sendResults(batch.toolUses, results)
    }

    /// Cancel on the waiting card: every proposed change is declined.
    func cancel() async {
        guard let batch = pending, !isWorking else { return }
        pending = nil
        pendingCardID = nil
        isWorking = true
        defer { isWorking = false }

        var results = batch.results
        for id in Set(batch.rows.map(\.toolUseID)) { results[id] = .text("User declined.") }
        setOutcome(.declined, on: batch.cardID)
        await sendResults(batch.toolUses, results)
    }

    // MARK: The loop

    private enum ToolOutput: Equatable {
        case text(String)
        case error(String)
    }

    private struct PendingBatch {
        struct Row {
            let toolUseID: String
            let change: ProposedChange
        }

        let cardID: UUID
        let toolUses: [ToolUse]
        /// Results already known (read tools, bad input), by tool use id.
        var results: [String: ToolOutput]
        let rows: [Row]

        func rowCount(for toolUseID: String) -> Int { rows.filter { $0.toolUseID == toolUseID }.count }
    }

    /// Adds the model's turn, shows its text, and runs its tools until the
    /// model is done or a card needs an answer.
    private func handle(_ first: AssistantReply) async {
        var reply = first
        while true {
            let text = reply.text
            if !text.isEmpty { entries.append(Entry(.assistant(text))) }

            // Anything but tool_use (end_turn, max_tokens, stop_sequence, a
            // value we've never seen) is a finished turn: show what arrived.
            guard reply.stopReason == "tool_use", !reply.toolUses.isEmpty else {
                // Kept only when the Worker would take it back: an empty turn
                // is turned away, and so is a tool call cut off without results.
                if !reply.content.isEmpty, reply.toolUses.isEmpty {
                    messages.append(["role": "assistant", "content": .array(reply.content)])
                }
                if text.isEmpty, reply.stopReason == "max_tokens" {
                    notice = "That answer ran long and got cut off. Try a narrower question."
                }
                return
            }
            messages.append(["role": "assistant", "content": .array(reply.content)])
            let uses = reply.toolUses
            guard toolRoundsSinceUserText() <= Self.maxToolRounds else {
                rollBackUnfinishedRound()
                notice = "That took too many steps. Try asking a simpler way."
                return
            }
            guard let context = makeContext() else {
                // The household went away mid-loop: the tool calls can't be
                // answered, so drop them rather than leave the history ending on
                // a tool_use with no results (every later send would fail).
                rollBackUnfinishedRound()
                notice = Self.noHouseholdLine
                return
            }

            var results: [String: ToolOutput] = [:]
            var rows: [PendingBatch.Row] = []
            for use in uses {
                if let read = readHandlers[use.name] {
                    switch read.run(use.input, refs, context) {
                    case .success(let text): results[use.id] = .text(text)
                    case .failure(let error): results[use.id] = .error(error.message)
                    }
                } else if let write = writeHandlers[use.name] {
                    switch write.propose(use.input, refs, context) {
                    case .success(let changes) where changes.isEmpty: results[use.id] = .text("Nothing to change.")
                    case .success(let changes): rows += changes.map { PendingBatch.Row(toolUseID: use.id, change: $0) }
                    case .failure(let error): results[use.id] = .error(error.message)
                    }
                } else {
                    results[use.id] = .error("Unknown tool \"\(use.name)\".")
                }
            }

            if !rows.isEmpty {
                let card = Card(rows: rows.map {
                    Card.Row(id: $0.change.id, title: $0.change.title, detail: $0.change.detail,
                             destructive: $0.change.destructive, warning: $0.change.warning,
                             kind: $0.change.kind)
                }, outcome: nil)
                let entry = Entry(.card(card))
                entries.append(entry)
                pending = PendingBatch(cardID: entry.id, toolUses: uses, results: results, rows: rows)
                pendingCardID = entry.id
                return
            }

            messages.append(Self.resultsMessage(uses, results))
            do {
                reply = try await request(messages)
            } catch {
                notice = Self.friendlyLine(for: error)
                return
            }
        }
    }

    /// Sends a finished card's results and carries on with the reply. If the
    /// send fails, the results stay in the conversation and go with the next message.
    private func sendResults(_ uses: [ToolUse], _ results: [String: ToolOutput]) async {
        messages.append(Self.resultsMessage(uses, results))
        do {
            let reply = try await request(messages)
            await handle(reply)
        } catch {
            notice = Self.friendlyLine(for: error)
        }
    }

    private func request(_ history: [JSONValue]) async throws -> AssistantReply {
        guard let context = makeContext() else { throw AssistantError.unexpected(0) }
        let snapshot = AssistantSnapshot.build(household: context.household, refs: refs, myName: context.myName,
                                               now: context.now, calendar: context.calendar)
        return try await client.send(model: AssistantModel.current(in: defaults), snapshot: snapshot,
                                     messages: Self.window(history))
    }

    private func makeContext() -> ToolContext? {
        let context = persistence.viewContext
        guard let household = persistence.currentHousehold(in: context) else { return nil }
        let name = defaults.string(forKey: SettingsKey.myName)?.trimmingCharacters(in: .whitespaces) ?? ""
        return ToolContext(household: household, context: context, persistence: persistence,
                           now: now(), calendar: calendar, myName: name)
    }

    private func setOutcome(_ outcome: Card.Outcome, on cardID: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == cardID }), case .card(var card) = entries[index].kind else { return }
        card.outcome = outcome
        entries[index].kind = .card(card)
    }

    // MARK: History rules

    /// A message the user typed (tool results are user messages too, but arrays).
    nonisolated static func isUserText(_ message: JSONValue) -> Bool {
        message["role"]?.string == "user" && (message["content"]?.string != nil
            || message["content"]?.array?.contains { $0["type"]?.string == "text" } == true)
    }

    private var lastUserTextIndex: Int? { messages.lastIndex(where: Self.isUserText) }

    private func toolRoundsSinceUserText() -> Int {
        let start = (lastUserTextIndex ?? -1) + 1
        return messages[start...].filter { message in
            message["role"]?.string == "assistant"
                && (message["content"]?.array ?? []).contains { $0["type"]?.string == "tool_use" }
        }.count
    }

    /// Drops the user's last message and everything after it, so the
    /// conversation never ends on a tool call without results.
    private func rollBackUnfinishedRound() {
        guard let index = lastUserTextIndex else { return }
        messages.removeSubrange(index...)
    }

    /// The last `maxMessages` messages, starting at something the user typed
    /// so no tool result is cut off from its call.
    nonisolated static func window(_ messages: [JSONValue], limit: Int = maxMessages) -> [JSONValue] {
        var start = max(0, messages.count - limit)
        while messages.count > limit, start < messages.count, !isUserText(messages[start]) { start += 1 }
        var history = start < messages.count ? Array(messages[start...]) : Array(messages.suffix(1))
        var keptImage = false
        for index in history.indices.reversed() {
            guard isUserText(history[index]), var blocks = history[index]["content"]?.array else { continue }
            for i in blocks.indices.reversed() where blocks[i]["type"]?.string == "image" {
                if keptImage { blocks[i] = ["type": "text", "text": "[photo sent earlier]"] }
                keptImage = true
            }
            history[index] = ["role": "user", "content": .array(blocks)]
        }
        return history
    }

    private static func resultsMessage(_ uses: [ToolUse], _ results: [String: ToolOutput]) -> JSONValue {
        let blocks: [JSONValue] = uses.map { use in
            var block: [String: JSONValue] = ["type": "tool_result", "tool_use_id": .string(use.id)]
            switch results[use.id] ?? .error("No result.") {
            case .text(let text):
                block["content"] = .string(text)
            case .error(let message):
                block["content"] = .string(message)
                block["is_error"] = true
            }
            return .object(block)
        }
        return ["role": "user", "content": .array(blocks)]
    }

    static func friendlyLine(for error: Error) -> String {
        (error as? AssistantError ?? .unexpected(0)).friendlyLine
    }
}
