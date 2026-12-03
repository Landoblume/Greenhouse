import CoreData
import SwiftUI

/// Plants you want and projects for the ones you have.
struct PlansView: View {
    @ObservedObject var household: Household
    @AppStorage(Collections.selectedKey) private var selectedCollection = ""
    @AppStorage("plansTab") private var tab = Tab.wishlist
    @FetchRequest private var wishes: FetchedResults<WishlistItem>
    @FetchRequest private var projects: FetchedResults<Project>
    @State private var addingWish = false
    @State private var editingWish: WishlistItem?
    @State private var buying: WishlistItem?
    @State private var addingProject = false

    enum Tab: String, CaseIterable, Identifiable {
        case wishlist, projects
        var id: Self { self }
        var label: String { self == .wishlist ? "Wishlist" : "Projects" }
    }

    init(household: Household) {
        self.household = household
        let wishRequest = NSFetchRequest<WishlistItem>(entityName: "WishlistItem")
        wishRequest.predicate = NSPredicate(format: "household == %@", household)
        wishRequest.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]
        _wishes = FetchRequest(fetchRequest: wishRequest)
        let projectRequest = NSFetchRequest<Project>(entityName: "Project")
        projectRequest.predicate = NSPredicate(format: "household == %@", household)
        projectRequest.sortDescriptors = [NSSortDescriptor(key: "createdAt", ascending: true)]
        _projects = FetchRequest(fetchRequest: projectRequest)
    }

    private var collection: PlantCollection? { Collections.find(selectedCollection, in: household) }
    private var shownWishes: [WishlistItem] { wishes.filter { Collections.contains(collection, $0) } }
    @ObservedObject private var archiving = ArchivingProjects.shared
    /// Done projects live in Settings → Archived projects (after a moment
    /// greyed out in place, see `ArchivingProjects`).
    private var shownProjects: [Project] {
        Plans.open(projects.filter { Collections.contains(collection, $0) }, keeping: archiving.ids)
    }

    var body: some View {
        NavigationStack {
            List {
                VStack(spacing: 10) {
                    Picker("Show", selection: $tab) {
                        ForEach(Tab.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal)
                    CollectionBar(household: household)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                switch tab {
                case .wishlist:
                    ForEach(shownWishes) { item in
                        WishRow(item: item, household: household) { editingWish = item } onGotIt: { buying = item }
                    }
                    .listRowBackground(GH.Palette.surface)
                case .projects:
                    ForEach(shownProjects) { project in
                        ProjectRow(project: project, household: household)
                    }
                    .listRowBackground(GH.Palette.surface)
                }
            }
            .ghScreen()
            .ghTabBarClearance()
            .overlay { emptyState }
            .navigationTitle("Plans")
            .toolbar {
                Button {
                    if tab == .wishlist { addingWish = true } else { addingProject = true }
                } label: { Image(systemName: "plus") }
                    .accessibilityLabel(tab == .wishlist ? "Add to wishlist" : "Add project")
            }
            .sheet(isPresented: $addingWish) { WishEditorView(household: household, item: nil) }
            .sheet(item: $editingWish) { WishEditorView(household: household, item: $0) }
            .sheet(item: $buying) { AddPlantView(household: household, wish: $0) }
            .sheet(isPresented: $addingProject) { ProjectEditorView(household: household, project: nil) }
            .navigationDestination(for: Project.self) { ProjectDetailView(project: $0, household: household) }
            .navigationDestination(for: Plant.self) { PlantDetailView(plant: $0, household: household) }
            .navigationDestination(for: CareHistoryRoute.self) { CareHistoryView(plant: $0.plant) }
        }
    }

    @ViewBuilder private var emptyState: some View {
        let where_ = collection.map { " in \($0.name ?? "this collection")" } ?? ""
        switch tab {
        case .wishlist where shownWishes.isEmpty:
            ContentUnavailableView("Nothing on the wishlist\(where_)", systemImage: "heart",
                                   description: Text("Tap + to note a plant you'd like. When you get it, tap Got it and it becomes a plant."))
                .allowsHitTesting(false)
        case .projects where shownProjects.isEmpty:
            ContentUnavailableView("No projects\(where_)", systemImage: "hammer",
                                   description: Text("Tap + for things to build or do, like painting a new greenhouse. Done ones move to Settings → Archived projects."))
                .allowsHitTesting(false)
        default:
            EmptyView()
        }
    }
}

struct WishRow: View {
    @ObservedObject var item: WishlistItem
    @ObservedObject var household: Household
    let onEdit: () -> Void
    let onGotIt: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            Button(action: onEdit) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.displayName).foregroundStyle(GH.Palette.ink)
                    if let latin = item.scientificName, latin != item.displayName {
                        Text(latin).font(.caption).italic().foregroundStyle(GH.Palette.ink2)
                    }
                    if let species = item.species {
                        Text(hint(for: species))
                            .font(.caption)
                            .foregroundStyle(GH.Palette.ink2)
                    }
                    if let notes = item.notes {
                        Text(notes).font(.caption).lineLimit(2)
                    }
                    if let by = item.addedBy {
                        Text("Added by \(by)").font(.caption2).foregroundStyle(GH.Palette.ink2)
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer()
            Button("Got it", action: onGotIt)
                .buttonStyle(.ghProminent)
                .controlSize(.small)
        }
    }

    /// e.g. "Likes bright, indirect · Not winter-hardy in 7a"
    private func hint(for species: Species) -> String {
        var parts = ["Likes \(species.light.lowercased())"]
        if let zone = household.hardinessZone, let number = USDAZone(zone)?.number {
            if number < species.zoneMin {
                parts.append("Not winter-hardy in \(zone)")
            } else if number > species.zoneMax {
                parts.append("May be too warm in \(zone)")
            } else {
                parts.append("Hardy outdoors in \(zone)")
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// Projects just ticked done. Each stays in its list for a moment, greyed
/// out and tagged "Archived", so the tap visibly lands before the row leaves
/// for Settings → Archived projects. Tapping the circle again in that moment
/// takes it back. Shared, so the Plans tab and plant pages agree.
@MainActor
final class ArchivingProjects: ObservableObject {
    static let shared = ArchivingProjects()
    static let linger: TimeInterval = 1.6

    @Published private(set) var ids: Set<NSManagedObjectID> = []
    /// Only the latest tick's timer may let a project go (tick, untick, tick).
    private var tokens: [NSManagedObjectID: UUID] = [:]

    func toggle(_ project: Project, animation: Animation, context: NSManagedObjectContext) {
        let id = project.objectID
        if project.isDone {
            tokens[id] = nil
            withAnimation(animation) {
                Plans.setDone(project, false)
                ids.remove(id)
            }
        } else {
            let token = UUID()
            tokens[id] = token
            withAnimation(animation) {
                Plans.setDone(project, true)
                ids.insert(id)
            }
            AccessibilityNotification.Announcement("Archived").post()
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.linger) { [weak self] in
                guard let self, self.tokens[id] == token else { return }
                self.tokens[id] = nil
                withAnimation(animation) { _ = self.ids.remove(id) }
            }
        }
        Persistence.shared.save(context)
    }
}

struct ProjectRow: View {
    @ObservedObject var project: Project
    let household: Household
    @Environment(\.managedObjectContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button {
                ArchivingProjects.shared.toggle(project, animation: reduceMotion ? GH.Motion.reduced : GH.Motion.press,
                                                context: context)
            } label: {
                Image(systemName: project.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(project.isDone ? GH.Palette.leaf : GH.Palette.ink2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(project.isDone ? "Mark not done" : "Mark done")
            // A value link, like the plant links on the project's page: mixing
            // these with view-based links in one stack makes SwiftUI pop the
            // project page when a plant is opened from it.
            NavigationLink(value: project) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(project.title ?? "Untitled project")
                            .strikethrough(project.isDone)
                            .foregroundStyle(project.isDone ? GH.Palette.ink2 : GH.Palette.ink)
                        Spacer(minLength: 0)
                        // A done row only shows for its moment before leaving the list.
                        if project.isDone {
                            Label("Archived", systemImage: "archivebox.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(GH.Palette.ink2)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(GH.Palette.surface2, in: Capsule())
                                .transition(.scale(scale: 0.8).combined(with: .opacity))
                        }
                    }
                    details
                        .opacity(project.isDone ? 0.45 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var details: some View {
        if let started = project.startedAt {
            Label("In progress since \(Lineage.format(started))", systemImage: "hammer.fill")
                .font(.caption)
                .foregroundStyle(GH.Palette.leafInk)
        }
        if let target = project.targetDate {
            Label("By \(Lineage.format(target))", systemImage: "calendar")
                .font(.caption)
                .foregroundStyle(target < Calendar.current.startOfDay(for: .now) ? GH.Palette.terraInk : GH.Palette.ink2)
        }
        let names = (project.plants ?? []).filter(\.isActive).map(\.displayName).sorted()
        if !names.isEmpty {
            Text(names.joined(separator: ", ")).font(.caption).foregroundStyle(GH.Palette.ink2).lineLimit(1)
        }
        ProjectSummary(project: project)
            .font(.caption)
            .foregroundStyle(GH.Palette.ink2)
        if let notes = project.notes {
            Text(notes).font(.caption).lineLimit(2)
        }
    }
}

struct WishEditorView: View {
    @ObservedObject var household: Household
    let item: WishlistItem?
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.myName) private var myName = ""
    @AppStorage(Collections.selectedKey) private var selectedCollection = ""
    @State private var species: Species?
    @State private var customLatin = ""
    @State private var notes = ""
    @State private var collection: PlantCollection?
    @State private var showingSpeciesPicker = false
    @State private var confirmingDelete = false

    private var latinName: String { species?.latin ?? customLatin }

    var body: some View {
        NavigationStack {
            Form {
                Section("Plant") {
                    Button { showingSpeciesPicker = true } label: {
                        if let species {
                            VStack(alignment: .leading) {
                                Text(species.primaryCommonName).foregroundStyle(GH.Palette.ink)
                                Text(species.latin).font(.caption).italic().foregroundStyle(GH.Palette.ink2)
                            }
                        } else if !customLatin.isEmpty {
                            Text(customLatin).italic()
                        } else {
                            Label("Choose species…", systemImage: "magnifyingglass")
                        }
                    }
                }
                .listRowBackground(GH.Palette.surface)
                Section("Notes") {
                    TextField("Where you saw it, a price, which color…", text: $notes, axis: .vertical)
                }
                .listRowBackground(GH.Palette.surface)
                let collections = Collections.pickable(in: household, keeping: collection)
                if !collections.isEmpty {
                    Section {
                        Picker("Collection", selection: $collection) {
                            Text("None").tag(PlantCollection?.none)
                            ForEach(collections) { Text($0.path).tag(Optional($0)) }
                        }
                    }
                    .listRowBackground(GH.Palette.surface)
                }
                if let item {
                    Section {
                        Button("Remove from wishlist", role: .destructive) { confirmingDelete = true }
                    }
                    .listRowBackground(GH.Palette.surface)
                    .confirmationDialog("Remove \(item.displayName)?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                        Button("Remove", role: .destructive) {
                            context.delete(item)
                            Persistence.shared.save(context)
                            dismiss()
                        }
                    }
                }
            }
            .ghScreen()
            .navigationTitle(item == nil ? "Add to wishlist" : "Wishlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(latinName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .sheet(isPresented: $showingSpeciesPicker) {
                SpeciesPickerView { picked in
                    species = picked
                    customLatin = ""
                } onCustom: { typed in
                    species = nil
                    customLatin = typed
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        if let item {
            species = item.species
            customLatin = item.species == nil ? (item.scientificName ?? "") : ""
            notes = item.notes ?? ""
            collection = item.collection
        } else {
            collection = Collections.find(selectedCollection, in: household)
        }
    }

    private func save() {
        if let item {
            item.scientificName = species?.latin ?? customLatin.trimmingCharacters(in: .whitespaces)
            item.commonName = species?.primaryCommonName
            item.catalogID = species?.id
            let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            item.notes = trimmed.isEmpty ? nil : trimmed
            item.collection = collection
        } else {
            Plans.addWish(species: species, scientificName: customLatin, notes: notes, by: myName,
                          collection: collection, household: household, context: context)
        }
        Persistence.shared.save(context)
        dismiss()
    }
}

struct ProjectEditorView: View {
    @ObservedObject var household: Household
    let project: Project?
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Collections.selectedKey) private var selectedCollection = ""
    @State private var title = ""
    @State private var notes = ""
    @State private var place = ""
    @State private var link = ""
    @State private var budget: Double?
    @State private var state: ProjectState = .planned
    @State private var hasTarget = false
    @State private var target = Date()
    @State private var plantIDs: Set<NSManagedObjectID> = []
    @State private var collection: PlantCollection?
    @State private var choosingPlants = false
    @State private var confirmingDelete = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What (e.g. Spray paint a new greenhouse)", text: $title)
                        .focused($titleFocused)
                    TextField("Notes, supplies, measurements…", text: $notes, axis: .vertical)
                }
                .listRowBackground(GH.Palette.surface)
                Section {
                    Picker("State", selection: $state) {
                        ForEach(ProjectState.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    Text("While a project is in progress, its plants get a green edge on the Plants tab.")
                }
                .listRowBackground(GH.Palette.surface)
                Section {
                    TextField("Where (e.g. back patio)", text: $place)
                    TextField("Link (inspiration, how-to, product)", text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    LabeledContent("Budget") {
                        TextField("None", value: $budget, format: .currency(code: Plans.currencyCode))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                }
                .listRowBackground(GH.Palette.surface)
                Section {
                    Toggle("Target date", isOn: $hasTarget)
                    if hasTarget {
                        DatePicker("By", selection: $target, displayedComponents: .date)
                        .tint(GH.Palette.leafDeep)
                    }
                }
                .listRowBackground(GH.Palette.surface)
                Section {
                    Button { choosingPlants = true } label: {
                        LabeledContent("For plants", value: plantIDs.isEmpty ? "None" : "\(plantIDs.count)")
                    }
                    .foregroundStyle(GH.Palette.ink)
                    let collections = Collections.pickable(in: household, keeping: collection)
                    if !collections.isEmpty {
                        Picker("Collection", selection: $collection) {
                            Text("None").tag(PlantCollection?.none)
                            ForEach(collections) { Text($0.path).tag(Optional($0)) }
                        }
                    }
                }
                .listRowBackground(GH.Palette.surface)
                if let project {
                    Section {
                        Button("Delete project", role: .destructive) { confirmingDelete = true }
                    }
                    .listRowBackground(GH.Palette.surface)
                    .confirmationDialog("Delete \(project.title ?? "this project")?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) {
                            context.delete(project)
                            Persistence.shared.save(context)
                            dismiss()
                        }
                    }
                }
            }
            .ghScreen()
            .navigationTitle(project == nil ? "New project" : "Edit project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .sheet(isPresented: $choosingPlants) {
                NavigationStack {
                    PlantChecklist(household: household, selected: $plantIDs)
                        .navigationTitle("Plants")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Done") { choosingPlants = false } }
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        if let project {
            title = project.title ?? ""
            notes = project.notes ?? ""
            state = Plans.state(of: project)
            place = project.place ?? ""
            link = project.link ?? ""
            budget = project.budget > 0 ? project.budget : nil
            hasTarget = project.targetDate != nil
            target = project.targetDate ?? Date()
            plantIDs = Set((project.plants ?? []).map(\.objectID))
            collection = project.collection
        } else {
            collection = Collections.find(selectedCollection, in: household)
            // A new project starts with its title, so open the keyboard there
            // (like a new care reminder).
            titleFocused = true
        }
    }

    private func save() {
        let plants = (household.plants ?? []).filter { plantIDs.contains($0.objectID) }.sorted { ($0.createdAt ?? .distantPast) < ($1.createdAt ?? .distantPast) }
        if let project {
            Plans.update(project, title: title, notes: notes, targetDate: hasTarget ? target : nil, plants: plants)
            project.collection = collection
            Plans.setState(project, state)
            Plans.updateDetails(project, budget: budget ?? 0, place: place, link: link)
        } else {
            let project = Plans.addProject(title: title, notes: notes, targetDate: hasTarget ? target : nil, plants: plants,
                                           collection: collection, household: household, context: context)
            Plans.setState(project, state)
            Plans.updateDetails(project, budget: budget ?? 0, place: place, link: link)
        }
        Persistence.shared.save(context)
        dismiss()
    }
}
