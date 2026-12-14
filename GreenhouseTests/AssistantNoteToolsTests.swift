import CoreData
import XCTest
@testable import Greenhouse

/// The plant-notes tools (v1.7.3): plant_notes reads one plant's notes,
/// add_note proposes a dated line and only ever appends.
@MainActor
final class AssistantNoteToolsTests: XCTestCase {
    private let now = day(2026, 12, 13, hour: 15)
    private let calendar = Calendar.current
    private var store: TestStore!
    private var refs: RefTable!

    override func setUp() async throws {
        store = TestStore()
        refs = RefTable()
    }

    private var context: ToolContext {
        ToolContext(household: store.household, context: store.context, persistence: store.persistence,
                    now: now, calendar: calendar, myName: "Pat Fakename")
    }

    private func plant(_ name: String, notes: String? = nil) -> Plant {
        let plant = store.plant(nickname: name, acquired: day(2026, 11, 20))
        plant.notes = notes
        store.save()
        return plant
    }

    private func read(_ input: JSONValue) throws -> [String: Any] {
        let text = try NoteTools.plantNotes.run(input, refs, context).get()
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func testSessionGetsBothTools() {
        XCTAssertEqual(NoteTools.readHandlers.map(\.name), ["plant_notes"])
        XCTAssertEqual(NoteTools.writeHandlers.map(\.name), ["add_note"])
    }

    // MARK: plant_notes

    func testReadsOnePlantsNotes() throws {
        let fern = plant("Fern", notes: "Repotted in May.\nHates the heater.")
        _ = plant("Ivy", notes: "Ivy's secret")
        let result = try read(["plant_ref": .string(refs.ref(for: fern))])
        XCTAssertEqual(result["notes"] as? String, "Repotted in May.\nHates the heater.")
        XCTAssertNil(result["older_notes_left_out"])
    }

    func testNoNotesIsNull() throws {
        let fern = plant("Fern", notes: "   ")
        let result = try read(["plant_ref": .string(refs.ref(for: fern))])
        XCTAssertTrue(result["notes"] is NSNull)
    }

    func testUnknownRefIsAnError() {
        guard case .failure = NoteTools.plantNotes.run(["plant_ref": "p99"], refs, context) else {
            return XCTFail("expected an error")
        }
    }

    func testLongNotesKeepTheNewestLines() {
        let old = String(repeating: "old line\n", count: 600)
        let shown = NoteTools.tail(old + "newest", limit: 100)
        XCTAssertTrue(shown.trimmed)
        XCTAssertTrue(shown.text.hasSuffix("newest"))
        XCTAssertTrue(shown.text.hasPrefix("old line"), "starts at a whole line")
        XCTAssertLessThanOrEqual(shown.text.count, 100)
    }

    // MARK: add_note

    func testAppendsADatedLineAndKeepsTheUsersWords() throws {
        let fern = plant("Fern", notes: "Repotted in May.")
        let changes = try NoteTools.addNote.propose(["plant_ref": .string(refs.ref(for: fern)),
                                                     "text": "Moved to the east window."], refs, context).get()
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes[0].kind, .note)
        XCTAssertEqual(changes[0].detail, "Moved to the east window.")
        XCTAssertEqual(fern.notes, "Repotted in May.", "nothing changes before Do it")
        XCTAssertNil(changes[0].precheck(context))
        XCTAssertTrue(changes[0].apply(context).hasPrefix("applied"))
        let lines = (fern.notes ?? "").components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "Repotted in May.")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[1].hasSuffix(": Moved to the east window."))
        XCTAssertTrue(lines[1].contains("13"), "dated today")
    }

    func testFirstNoteOnAnEmptyPlantIsJustTheLine() {
        let line = NoteTools.appending("Bought at the market.", to: nil, on: now, calendar: calendar)
        XCTAssertFalse(line.contains("\n"))
        XCTAssertTrue(line.hasSuffix(": Bought at the market."))
    }

    func testFoldsNewlinesAndTurnsAwayBadText() throws {
        let fern = plant("Fern")
        let ref = JSONValue.string(refs.ref(for: fern))
        let changes = try NoteTools.addNote.propose(["plant_ref": ref, "text": "Two\n\n lines"], refs, context).get()
        XCTAssertEqual(changes[0].detail, "Two lines")
        for text in ["  \n ", String(repeating: "a", count: NoteTools.maxNoteLength + 1)] {
            guard case .failure = NoteTools.addNote.propose(["plant_ref": ref, "text": .string(text)], refs, context) else {
                return XCTFail("expected an error for \(text.prefix(10))")
            }
        }
    }

    func testSkipsWhenThePlantIsGoneByDoIt() throws {
        let fern = plant("Fern")
        let changes = try NoteTools.addNote.propose(["plant_ref": .string(refs.ref(for: fern)), "text": "Hi"], refs, context).get()
        store.context.delete(fern)
        store.save()
        XCTAssertEqual(changes[0].precheck(context), "that plant is gone")
    }
}
