import PhotosUI
import SwiftUI

/// The assistant chat: the sheet every entry point opens. Typing uses a plain
/// text field, so the keyboard's dictation mic works as is.
@MainActor
struct AssistantChatView: View {
    @ObservedObject var session: AssistantSession
    @Environment(\.dismiss) private var dismiss
    @State private var cameraOpen = false
    @State private var libraryOpen = false
    @State private var selection: PhotosPickerItem?
    @State private var shot: UIImage?
    @FocusState private var inputFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `AssistantChatView()` opens the app's one conversation
    /// (`AssistantSession.shared`); tests and previews can pass their own.
    init(session: AssistantSession) {
        self.session = session
    }

    init() {
        self.init(session: .shared)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: GH.Space.s) {
                        if session.entries.isEmpty { intro }
                        ForEach(session.entries) { entry in
                            row(entry).id(entry.id)
                        }
                        if session.isWorking {
                            AssistantAvatarRow { ThinkingDots(animated: !reduceMotion) }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("Thinking")
                                .id(Self.workingID)
                        }
                        if let notice = session.notice ?? (session.isSetUp ? nil : AssistantError.notConfigured.friendlyLine) {
                            Label(notice, systemImage: "exclamationmark.bubble")
                                .font(.subheadline)
                                .foregroundStyle(GH.Palette.terraInk)
                                .id(Self.noticeID)
                        }
                    }
                    .padding(GH.Space.m)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: session.entries) { _, entries in
                    guard let last = entries.last else { return }
                    withAnimation(GH.Motion.enter) { proxy.scrollTo(last.id, anchor: .bottom) }
                }
                .onChange(of: session.isWorking) { _, working in
                    if working { withAnimation(GH.Motion.enter) { proxy.scrollTo(Self.workingID, anchor: .bottom) } }
                }
                .onChange(of: session.notice) { _, notice in
                    if notice != nil { withAnimation(GH.Motion.enter) { proxy.scrollTo(Self.noticeID, anchor: .bottom) } }
                }
            }
            .background(GH.Palette.paper.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { inputBar }
            .navigationTitle("Assistant")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private static let workingID = "working"
    private static let noticeID = "notice"

    private var intro: some View {
        VStack(alignment: .leading, spacing: GH.Space.xs) {
            Text("Ask about your plants")
                .font(.ghRounded(.title3))
                .foregroundStyle(GH.Palette.ink)
            Text("What needs water today, how often to water a cutting in LECA, or help planning a project. Anything that would change your plants or reminders waits for you to tap Do it.")
                .font(.subheadline)
                .foregroundStyle(GH.Palette.ink2)
            VStack(alignment: .leading, spacing: GH.Space.xs) {
                ForEach(Self.starters) { starter in
                    Button {
                        guard !session.isWorking else { return }
                        session.draft = starter.text
                        Task { await session.send() }
                    } label: {
                        Label {
                            Text(starter.text)
                                .foregroundStyle(GH.Palette.ink)
                        } icon: {
                            Image(systemName: starter.symbol)
                                .foregroundStyle(starter.tint)
                        }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, GH.Space.s)
                        .padding(.vertical, GH.Space.xs)
                        .background(GH.Palette.surface, in: RoundedRectangle(cornerRadius: GH.Radius.chip, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: GH.Radius.chip, style: .continuous).stroke(GH.Palette.line))
                    }
                    .buttonStyle(.plain)
                    .disabled(startersDisabled)
                }
            }
            .padding(.top, GH.Space.xs)
        }
        .padding(.bottom, GH.Space.s)
    }

    /// Chips stay off while a reply is coming, when the assistant isn't set up,
    /// or when something is typed (a chip never overwrites it).
    private var startersDisabled: Bool {
        session.isWorking || session.pendingPhoto != nil || selection != nil || !session.isSetUp
            || !session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Tappable first questions for the empty chat; each sends its text.
    struct Starter: Identifiable {
        let text: String
        let symbol: String
        let tint: Color
        var id: String { text }
    }

    static let starters: [Starter] = [
        Starter(text: "What needs water today?", symbol: "drop.fill", tint: GH.Palette.sky),
        Starter(text: "Review my watering schedule", symbol: "calendar", tint: GH.threads[2]),
        Starter(text: "Plan a project", symbol: "checklist", tint: GH.Palette.terra),
    ]

    @ViewBuilder
    private func row(_ entry: AssistantSession.Entry) -> some View {
        switch entry.kind {
        case .user(let text, let thumbnail):
            HStack {
                Spacer(minLength: GH.Space.xl)
                VStack(alignment: .trailing) {
                    if let thumbnail {
                        Image(uiImage: thumbnail).resizable().scaledToFit().frame(maxWidth: 160)
                    }
                    Text(text)
                }
                    .foregroundStyle(GH.Palette.terraInk)
                    .padding(.horizontal, GH.Space.s)
                    .padding(.vertical, GH.Space.xs)
                    .background(GH.Palette.terraSoft, in: RoundedRectangle(cornerRadius: GH.Radius.chip, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: GH.Radius.chip, style: .continuous).stroke(GH.Palette.terra.opacity(0.25)))
                    .textSelection(.enabled)
            }
        case .assistant(let text):
            AssistantAvatarRow {
                Text(Self.markdown(text))
                    .foregroundStyle(GH.Palette.ink)
                    .textSelection(.enabled)
            }
        case .card(let card):
            AssistantConfirmCard(
                card: card,
                isPending: session.pendingCardID == entry.id,
                isWorking: session.isWorking,
                onConfirm: { Task { await session.confirm() } },
                onCancel: { Task { await session.cancel() } }
            )
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: GH.Space.xs) {
            if let photo = session.pendingPhoto {
                Button { session.pendingPhoto = nil } label: {
                    Image(uiImage: photo.thumbnail).resizable().scaledToFill()
                        .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette)
                                .foregroundStyle(.white, .black)
                        }
                }
                .accessibilityLabel("Remove photo")
            } else if selection != nil {
                ProgressView()
            } else {
                Menu {
                    Button("Take photo", systemImage: "camera") { cameraOpen = true }
                        .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                    Button("Choose from library", systemImage: "photo") { libraryOpen = true }
                } label: {
                    Image(systemName: "photo.badge.plus").frame(width: 40, height: 44)
                }
                .accessibilityLabel("Attach photo")
                .disabled(session.isWorking)
            }
            TextField("Ask about your plants", text: $session.draft, axis: .vertical)
                .lineLimit(1...5)
                .focused($inputFocused)
                .padding(.horizontal, GH.Space.s)
                .padding(.vertical, 10)
                .background(GH.Palette.surface2, in: RoundedRectangle(cornerRadius: GH.Radius.control, style: .continuous))
            Button {
                Task { await session.send() }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(session.canSend ? GH.Palette.leaf : GH.Palette.ink2.opacity(0.4))
            }
            .disabled(!session.canSend || selection != nil)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, GH.Space.m)
        .padding(.vertical, GH.Space.xs)
        .background(.bar)
        .photosPicker(isPresented: $libraryOpen, selection: $selection, matching: .images)
        .task(id: selection) {
            guard let selection else { return }
            let data = try? await selection.loadTransferable(type: Data.self)
            guard !Task.isCancelled else { return }
            self.selection = nil
            session.stage(photo: data ?? Data(), plantName: nil)
        }
        .fullScreenCover(isPresented: $cameraOpen, onDismiss: {
            if let shot { session.stage(image: shot) }
            shot = nil
        }) {
            CameraPicker(image: $shot).ignoresSafeArea()
        }
    }

    /// Bold and italics from the model, without headings or lists turning into blocks.
    static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// The changes the assistant wants to make, waiting for the user's OK. One
/// row per change; deletes are red; a warning line when something's off.
struct AssistantConfirmCard: View {
    let card: AssistantSession.Card
    let isPending: Bool
    let isWorking: Bool
    let onConfirm: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: GH.Space.s) {
            Text(card.rows.count == 1 ? "Make this change?" : "Make these \(card.rows.count) changes?")
                .font(.ghEyebrow)
                .textCase(.uppercase)
                .tracking(0.7)
                .foregroundStyle(GH.Palette.ink2)
            ForEach(card.rows) { row in
                rowView(row)
            }
            if isPending {
                HStack(spacing: GH.Space.s) {
                    Button("Cancel", role: .cancel, action: onCancel)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Spacer()
                    Button(card.confirmTitle, action: onConfirm)
                        .buttonStyle(.ghProminent)
                        .controlSize(.small)
                }
                .disabled(isWorking)
                .padding(.top, GH.Space.xxs)
            } else if let outcome = card.outcome {
                outcomeView(outcome)
            }
        }
        .padding(GH.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ghCard(radius: GH.Radius.card)
    }

    private func rowView(_ row: AssistantSession.Card.Row) -> some View {
        HStack(alignment: .top, spacing: GH.Space.xs) {
            KindBadge(kind: row.destructive ? .delete : row.kind)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(row.destructive ? Color.red : GH.Palette.ink)
                if let detail = row.detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(GH.Palette.ink2)
                }
                if let warning = row.warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(GH.Palette.terraInk)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func outcomeView(_ outcome: AssistantSession.Card.Outcome) -> some View {
        switch outcome {
        case .declined:
            Label("Cancelled. Nothing changed.", systemImage: "xmark.circle")
                .font(.subheadline)
                .foregroundStyle(GH.Palette.ink2)
        case .applied(let count, let skipped):
            VStack(alignment: .leading, spacing: 2) {
                Label(count == 0 ? "Nothing needed changing." : "Done.", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(GH.Palette.leafInk)
                ForEach(skipped, id: \.self) { line in
                    Text("Skipped \(line)")
                        .font(.footnote)
                        .foregroundStyle(GH.Palette.ink2)
                }
            }
        }
    }
}

// MARK: - Look

extension ChangeKind {
    /// SF Symbol for the row.
    var symbol: String {
        switch self {
        case .generic: "checkmark"
        case .done: "drop.fill"
        case .snooze: "moon.zzz.fill"
        case .interval: "arrow.triangle.2.circlepath"
        case .add: "plus"
        case .delete: "trash.fill"
        case .project: "checklist"
        case .note: "note.text"
        }
    }

    /// Calm palette colors: sky for done/water, honey for snooze, plum for
    /// interval, leaf for add, red for delete, terra for a project, deep leaf for a note.
    var tint: Color {
        switch self {
        case .generic, .add: GH.Palette.leaf
        case .done: GH.Palette.sky
        case .snooze: GH.threads[4]
        case .interval: GH.threads[2]
        case .delete: .red
        case .project: GH.Palette.terra
        case .note: GH.Palette.leafDeep
        }
    }

    /// Honey is under 3:1 on the light card, so its glyph gets a wash of ink.
    var glyphDarkening: Double { self == .snooze ? 0.4 : 0 }
}

/// A row's round badge: the kind's symbol on a soft wash of its color.
private struct KindBadge: View {
    let kind: ChangeKind

    var body: some View {
        ZStack {
            Circle().fill(kind.tint.opacity(0.16))
            Image(systemName: kind.symbol)
                .foregroundStyle(kind.tint)
                .overlay {
                    Image(systemName: kind.symbol)
                        .foregroundStyle(GH.Palette.ink.opacity(kind.glyphDarkening))
                }
                .font(.system(size: 13, weight: .bold))
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }
}

/// An assistant bubble with a small leaf avatar beside it (SF Symbols has no sprout).
private struct AssistantAvatarRow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: GH.Space.xs) {
            Image(systemName: "leaf.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(GH.Palette.leafInk)
                .frame(width: 28, height: 28)
                .background(GH.Palette.leafSoft, in: Circle())
                .accessibilityHidden(true)
            content
                .padding(.horizontal, GH.Space.s)
                .padding(.vertical, GH.Space.xs)
                .background(GH.Palette.surface, in: RoundedRectangle(cornerRadius: GH.Radius.chip, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: GH.Radius.chip, style: .continuous).stroke(GH.Palette.line))
            Spacer(minLength: GH.Space.xl)
        }
    }
}

/// Three dots that take turns swelling. Still under Reduce Motion.
private struct ThinkingDots: View {
    let animated: Bool
    private static let colors = [GH.threads[0], GH.threads[4], GH.threads[2]]
    private static let step = 0.4

    var body: some View {
        TimelineView(.animation(minimumInterval: Self.step, paused: !animated)) { timeline in
            let phase = animated ? Int(timeline.date.timeIntervalSinceReferenceDate / Self.step) % 3 : -1
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(Self.colors[index])
                        .frame(width: 8, height: 8)
                        .scaleEffect(phase == index ? 1.3 : 1)
                        .opacity(phase < 0 || phase == index ? 1 : 0.45)
                        .animation(GH.Motion.dot, value: phase)
                }
            }
            .frame(height: 22)
        }
    }
}
