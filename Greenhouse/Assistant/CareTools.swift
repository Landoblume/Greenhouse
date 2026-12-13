import CoreData

/// The assistant's care write tools: `mark_done`, `snooze`, `change_interval`,
/// `add_task`, `delete_task`. Each proposes rows for the confirm card and
/// applies them through CareSchedule, the same code the Care tab uses.
enum CareTools {
    static let handlers: [WriteToolHandler] = []
}
