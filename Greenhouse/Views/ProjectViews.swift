import CoreData
import SwiftUI

/// "2 of 5 steps · $40 of $120 spent" under a project's title.
struct ProjectSummary: View {
    @ObservedObject var project: Project

    var body: some View {
        let parts = Self.parts(for: project)
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
        }
    }

    static func parts(for project: Project) -> [String] {
        var parts: [String] = []
        let progress = Plans.stepProgress(of: project)
        if progress.total > 0 { parts.append("\(progress.done) of \(progress.total) steps") }
        let spent = Plans.spent(on: project)
        if project.budget > 0 {
            parts.append("\(money(spent)) of \(money(project.budget)) spent")
        } else if Plans.estimatedCost(of: project) > 0 {
            parts.append("\(money(spent)) spent")
        }
        return parts
    }

    static func money(_ amount: Double) -> String {
        amount.formatted(.currency(code: Plans.currencyCode).precision(.fractionLength(amount.rounded() == amount ? 0 : 2)))
    }
}

/// Everything about one project: where it stands, its plants, steps,
/// supplies and costs, and notes.
struct ProjectDetailView: View {
    @ObservedObject var project: Project
    let household: Household
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var newStep = ""
    @State private var newSupply = ""
    @State private var newSupplyCost: Double?
    @State private var notes: String
    @FocusState private var notesFocused: Bool

    init(project: Project, household: Household) {
        _project = ObservedObject(wrappedValue: project)
        self.household = household
        _notes = State(initialValue: project.notes ?? "")
    }

    var body: some View {
        List {
            Section {
                Picker("State", selection: Binding(
                    get: { Plans.state(of: project) },
                    set: {
                        Plans.setState(project, $0)
                        Persistence.shared.save(context)
                    }
                )) {
                    ForEach(ProjectState.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if let started = project.startedAt {
                    LabeledContent("Started", value: Lineage.format(started))
                }
                if let target = project.targetDate {
                    LabeledContent("Target", value: Lineage.format(target))
                }
                if let done = project.doneAt, project.isDone {
                    LabeledContent("Finished", value: Lineage.format(done))
                }
                if let place = project.place {
                    LabeledContent("Where", value: place)
                }
                if let link = project.link, let url = URL(string: link.contains("://") ? link : "https://\(link)") {
                    Link(destination: url) {
                        Label(url.host() ?? link, systemImage: "link")
                    }
                }
                if let collection = project.collection?.path {
                    LabeledContent("Collection", value: collection)
                }
            } footer: {
                if project.isDone {
                    Label("Archived. It's in Settings → Archived projects, where you can bring it back.", systemImage: "archivebox")
                }
            }
            .listRowBackground(GH.Palette.surface)

            let plants = (project.plants ?? []).filter(\.isActive).sorted { $0.displayName < $1.displayName }
            if !plants.isEmpty {
                Section("Plants") {
                    ForEach(plants) { plant in
                        NavigationLink(value: plant) {
                            HStack {
                                PlantPhotoView(photo: PlantPhotos.cover(for: plant), maxPixel: 120)
                                    .frame(width: 36, height: 36)
                                    .clipShape(RoundedRectangle(cornerRadius: GH.Radius.chip, style: .continuous))
                                Text(plant.displayName)
                            }
                        }
                    }
                }
                .listRowBackground(GH.Palette.surface)
            }

            Section {
                ForEach(Plans.items(.step, of: project)) { step in
                    ItemRow(item: step)
                }
                .onDelete { delete(Plans.items(.step, of: project), at: $0) }
                HStack {
                    TextField("Add a step", text: $newStep)
                        .onSubmit(addStep)
                    Button("Add", action: addStep)
                        .disabled(newStep.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                let progress = Plans.stepProgress(of: project)
                Text(progress.total > 0 ? "Steps (\(progress.done) of \(progress.total) done)" : "Steps")
            }
            .listRowBackground(GH.Palette.surface)

            Section {
                ForEach(Plans.items(.supply, of: project)) { supply in
                    ItemRow(item: supply)
                }
                .onDelete { delete(Plans.items(.supply, of: project), at: $0) }
                HStack {
                    TextField("Add a supply", text: $newSupply)
                        .onSubmit(addSupply)
                    TextField("Cost", value: $newSupplyCost, format: .currency(code: Plans.currencyCode))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 90)
                    Button("Add", action: addSupply)
                        .disabled(newSupply.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("Supplies")
            } footer: {
                costFooter
            }
            .listRowBackground(GH.Palette.surface)

            Section("Notes") {
                TextField("Ideas, measurements, colors, what worked…", text: $notes, axis: .vertical)
                    .lineLimit(4...)
                    .focused($notesFocused)
            }
            .listRowBackground(GH.Palette.surface)
        }
        .ghScreen()
        .navigationTitle(project.title ?? "Project")
        .toolbar {
            ToolbarItem(placement: .primaryAction) { Button("Edit") { editing = true } }
            if notesFocused {
                ToolbarItem(placement: .keyboard) { Button("Done") { notesFocused = false } }
            }
        }
        .onChange(of: notesFocused) { _, focused in if !focused { saveNotes() } }
        .onDisappear(perform: saveNotes)
        .onChange(of: project.notes) { _, saved in
            // Edited in the editor sheet or on the other phone.
            if !notesFocused { notes = saved ?? "" }
        }
        .sheet(isPresented: $editing, onDismiss: {
            // Deleted from the editor: nothing left to show.
            if project.isDeleted || project.managedObjectContext == nil { dismiss() }
        }) {
            ProjectEditorView(household: household, project: project)
        }
    }

    @ViewBuilder private var costFooter: some View {
        let estimated = Plans.estimatedCost(of: project)
        let spent = Plans.spent(on: project)
        if estimated > 0 || project.budget > 0 {
            VStack(alignment: .leading, spacing: 2) {
                Text("Supplies add up to \(ProjectSummary.money(estimated)); \(ProjectSummary.money(spent)) bought so far.")
                if project.budget > 0 {
                    let left = project.budget - estimated
                    Text(left >= 0
                         ? "Budget \(ProjectSummary.money(project.budget)): \(ProjectSummary.money(left)) to spare."
                         : "Budget \(ProjectSummary.money(project.budget)): \(ProjectSummary.money(-left)) over.")
                        .foregroundStyle(left >= 0 ? GH.Palette.ink2 : GH.Palette.terraInk)
                }
            }
        } else {
            Text("Tick a supply once it's bought.")
        }
    }

    private func addStep() {
        Plans.addItem(.step, title: newStep, to: project, household: household, context: context)
        Persistence.shared.save(context)
        newStep = ""
    }

    private func addSupply() {
        Plans.addItem(.supply, title: newSupply, cost: newSupplyCost ?? 0, to: project, household: household, context: context)
        Persistence.shared.save(context)
        newSupply = ""
        newSupplyCost = nil
    }

    private func delete(_ items: [ProjectItem], at offsets: IndexSet) {
        offsets.map { items[$0] }.forEach(context.delete)
        Persistence.shared.save(context)
    }

    private func saveNotes() {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = trimmed.isEmpty ? nil : trimmed
        guard project.managedObjectContext != nil, value != project.notes else { return }
        project.notes = value
        Persistence.shared.save(context)
    }
}

/// Settings → Archived projects. Pushed with a value link, because the
/// project page it opens links onward to plants (see CLAUDE.md, Navigation).
struct ArchivedProjectsRoute: Hashable {}

/// Settings → Archived projects: open a done one, or bring it back.
struct ArchivedProjectsView: View {
    @ObservedObject var household: Household
    @Environment(\.managedObjectContext) private var context
    /// Fetched (not read off the household) so ticking or unticking a
    /// project, here or on the other phone, redraws the list.
    @FetchRequest private var projects: FetchedResults<Project>

    init(household: Household) {
        self.household = household
        let request = NSFetchRequest<Project>(entityName: "Project")
        request.predicate = NSPredicate(format: "household == %@", household)
        request.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]
        _projects = FetchRequest(fetchRequest: request)
    }

    var body: some View {
        let archived = Plans.archived(projects)
        List {
            Section {
                ForEach(archived) { project in
                    HStack {
                        NavigationLink(value: project) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(project.title ?? "Untitled project")
                                Text(caption(for: project))
                                    .font(.caption)
                                    .foregroundStyle(GH.Palette.ink2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Button("Bring back") {
                            // The same as unticking its circle on the Plans tab.
                            Plans.setDone(project, false)
                            Persistence.shared.save(context)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            } footer: {
                Text("Done projects leave the Plans tab and plant pages. Bring one back to put it on the Plans tab again.")
            }
            .listRowBackground(GH.Palette.surface)
        }
        .ghScreen()
        .overlay {
            if archived.isEmpty {
                ContentUnavailableView("Nothing archived", systemImage: "archivebox",
                                       description: Text("Tap a project's circle on the Plans tab when it's done."))
            }
        }
        .navigationTitle("Archived projects")
    }

    /// e.g. "Done Oct 9, 2026 · Greenhouse"
    private func caption(for project: Project) -> String {
        var parts: [String] = []
        if let done = project.doneAt { parts.append("Done \(Lineage.format(done))") }
        if let collection = project.collection?.path { parts.append(collection) }
        return parts.isEmpty ? "Done" : parts.joined(separator: " · ")
    }
}

/// A step or supply: tap the circle to tick it off.
private struct ItemRow: View {
    @ObservedObject var item: ProjectItem
    @Environment(\.managedObjectContext) private var context

    var body: some View {
        HStack {
            Button {
                item.isDone.toggle()
                Persistence.shared.save(context)
            } label: {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(item.isDone ? GH.Palette.leaf : GH.Palette.ink2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.isDone ? "Mark not done" : (item.kindValue == .supply ? "Mark bought" : "Mark done"))
            Text(item.title ?? "")
                .strikethrough(item.isDone)
                .foregroundStyle(item.isDone ? GH.Palette.ink2 : GH.Palette.ink)
            Spacer()
            if item.kindValue == .supply, item.cost > 0 {
                Text(ProjectSummary.money(item.cost))
                    .foregroundStyle(GH.Palette.ink2)
            }
        }
    }
}
