import SwiftUI

/// The assistant chat: the sheet every entry point opens. Typing uses a plain
/// text field, so the keyboard's dictation mic works as is.
@MainActor
struct AssistantChatView: View {
    @ObservedObject var session: AssistantSession
    @Environment(\.dismiss) private var dismiss
    @FocusState private var inputFocused: Bool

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
                            ProgressView()
                                .padding(.vertical, GH.Space.xs)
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
        }
        .padding(.bottom, GH.Space.s)
    }

    @ViewBuilder
    private func row(_ entry: AssistantSession.Entry) -> some View {
        switch entry.kind {
        case .user(let text):
            HStack {
                Spacer(minLength: GH.Space.xl)
                Text(text)
                    .foregroundStyle(GH.Palette.onLeaf)
                    .padding(.horizontal, GH.Space.s)
                    .padding(.vertical, GH.Space.xs)
                    .background(GH.Palette.leaf, in: RoundedRectangle(cornerRadius: GH.Radius.chip, style: .continuous))
                    .textSelection(.enabled)
            }
        case .assistant(let text):
            HStack {
                Text(Self.markdown(text))
                    .foregroundStyle(GH.Palette.ink)
                    .padding(.horizontal, GH.Space.s)
                    .padding(.vertical, GH.Space.xs)
                    .background(GH.Palette.surface, in: RoundedRectangle(cornerRadius: GH.Radius.chip, style: .continuous))
                    .textSelection(.enabled)
                Spacer(minLength: GH.Space.xl)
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
            .disabled(!session.canSend)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, GH.Space.m)
        .padding(.vertical, GH.Space.xs)
        .background(.bar)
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
        HStack(alignment: .firstTextBaseline, spacing: GH.Space.xs) {
            Image(systemName: row.destructive ? "trash.fill" : "checkmark.circle")
                .foregroundStyle(row.destructive ? Color.red : GH.Palette.leaf)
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
