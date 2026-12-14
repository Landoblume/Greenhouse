import CoreData

/// The assistant's plant-notes tools (v1.7.3): `plant_notes` reads one
/// plant's notes, `add_note` proposes a dated line at the end of them.
///
/// Privacy: notes stay out of the snapshot. They leave the phone only when
/// the model asks for one plant's notes, because the chat is about it.
enum NoteTools {
    static let readHandlers: [ReadToolHandler] = [plantNotes]
    static let writeHandlers: [WriteToolHandler] = [addNote]

    /// Longest note the assistant can add in one go.
    static let maxNoteLength = 500
    /// Most of a plant's notes `plant_notes` sends; the newest end is kept.
    static let maxReadLength = 4000

    /// "Dec 13: Moved to the east window." on a new line after what's there.
    /// The user's own words are never changed, only added to.
    static func appending(_ note: String, to existing: String?, on date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        let line = "\(formatter.string(from: date)): \(note)"
        guard let existing = PlantFactory.cleanNotes(existing ?? "") else { return line }
        return existing + "\n" + line
    }

    /// The last `limit` characters, starting at a line, so the newest notes win.
    static func tail(_ notes: String, limit: Int) -> (text: String, trimmed: Bool) {
        guard notes.count > limit else { return (notes, false) }
        let cut = String(notes.suffix(limit))
        if let newline = cut.firstIndex(of: "\n") { return (String(cut[cut.index(after: newline)...]), true) }
        return (cut, true)
    }

    // MARK: - plant_notes

    /// `plant_notes { plant_ref }`: the plant's notes, or null when it has none.
    static let plantNotes = ReadToolHandler(name: "plant_notes") { input, refs, context in
        let plant: Plant
        do {
            plant = try refs.requirePlant(try input.requiredString("plant_ref"), in: context.context)
        } catch let error as ToolInputError {
            return .failure(error)
        } catch {
            return .failure(ToolInputError("\(error)"))
        }
        var result: [String: JSONValue] = ["plant_ref": .string(refs.ref(for: plant))]
        if let notes = PlantFactory.cleanNotes(plant.notes ?? "") {
            let shown = tail(notes, limit: maxReadLength)
            result["notes"] = .string(shown.text)
            if shown.trimmed { result["older_notes_left_out"] = .bool(true) }
        } else {
            result["notes"] = .null
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let text = (try? encoder.encode(JSONValue.object(result))).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return .success(text)
    }

    // MARK: - add_note

    /// `add_note { plant_ref, text }`: one card row; Do it adds a dated line
    /// at the end of the plant's notes.
    static let addNote = WriteToolHandler(name: "add_note", proposing: { input, refs, context in
        let plantRef = try input.requiredString("plant_ref")
        let raw = try input.requiredString("text")
        // One line per note keeps the dated list readable.
        let text = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !text.isEmpty else { throw ToolInputError("text is empty.") }
        guard text.count <= maxNoteLength else {
            throw ToolInputError("text must be at most \(maxNoteLength) characters.")
        }
        let plant = try refs.requirePlant(plantRef, in: context.context)
        return [ProposedChange(
            title: "\(plant.displayName): add a note",
            detail: text,
            kind: .note,
            precheck: { live in refs.plant(plantRef, in: live.context) == nil ? "that plant is gone" : nil },
            apply: { live in
                guard let plant = refs.plant(plantRef, in: live.context) else { return "skipped: that plant is gone" }
                plant.notes = appending(text, to: plant.notes, on: live.now, calendar: live.calendar)
                return "applied: note added to the end of the plant's notes."
            }
        )]
    })
}
