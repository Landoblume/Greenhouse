import SwiftUI

/// The assistant's ways in. The floating button and the Settings row both
/// call `openAssistant`, which `MainTabView` provides, so they open the same
/// sheet and the same conversation.
enum AssistantEntry {
    /// What the toast says after Hide button.
    static let hiddenToast = "Bring it back in Settings."

    /// Whether the floating button shows on this phone (default on).
    static func showsButton(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: AssistantKey.showButton) as? Bool ?? true
    }

    /// Hides the floating button on this phone. The Settings row still opens the chat.
    static func hideButton(in defaults: UserDefaults = .standard) {
        defaults.set(false, forKey: AssistantKey.showButton)
    }
}

private struct OpenAssistantKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    /// Opens the assistant chat sheet. Set once by `MainTabView`.
    var openAssistant: @MainActor () -> Void {
        get { self[OpenAssistantKey.self] }
        set { self[OpenAssistantKey.self] = newValue }
    }
}

/// Round floating button for the assistant. Tap opens the chat; long-press
/// offers Hide button.
struct AssistantButton: View {
    /// Width and height of the round button.
    static let size: CGFloat = 56

    let open: () -> Void
    let hide: () -> Void

    var body: some View {
        Button(action: open) {
            Image(systemName: "sparkles")
                .font(.system(.title2, weight: .semibold))
                .foregroundStyle(GH.Palette.leafInk)
                .frame(width: Self.size, height: Self.size)
                .background(.ultraThinMaterial, in: Circle())
                .overlay(Circle().strokeBorder(GH.Palette.line, lineWidth: 1))
                .shadow(color: .black.opacity(0.10), radius: 18, y: 8)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(role: .destructive, action: hide) {
                Label("Hide button", systemImage: "eye.slash")
            }
        } preview: {
            Image(systemName: "sparkles")
                .font(.system(.title, weight: .semibold))
                .foregroundStyle(GH.Palette.leafInk)
                .padding(GH.Space.l)
        }
        .accessibilityLabel("Assistant")
        .accessibilityHint("Ask about your plants")
        .accessibilityAction(named: "Hide button", hide)
    }
}

/// The short message shown after hiding the button.
struct AssistantToast: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(text)
            .font(.ghRounded(.headline, weight: .bold))
            .foregroundStyle(GH.Palette.leafInk)
            .padding(.horizontal, GH.Space.m)
            .padding(.vertical, GH.Space.s)
            .background(GH.Palette.leafSoft, in: RoundedRectangle(cornerRadius: GH.Radius.control, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 14, y: 8)
            .padding(.horizontal, GH.Space.screen)
            .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
            .accessibilityElement(children: .combine)
    }
}
