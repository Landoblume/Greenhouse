import Foundation

/// Per-phone assistant settings (AppStorage keys). Not synced.
enum AssistantKey {
    /// Whether the floating assistant button shows on the tabs. Default true.
    static let showButton = "assistantShowButton"
    /// Which model answers: an `AssistantModel` raw value. Default haiku.
    static let model = "assistantModel"
    /// A random id this phone sends as `x-device-id`, so the Worker can rate
    /// limit per phone. Not the vendor id: it identifies nothing outside the chat.
    static let deviceID = "assistantDeviceID"
}

/// The two models the Worker offers. The Worker maps the name to the model id.
enum AssistantModel: String, CaseIterable, Identifiable {
    case haiku, sonnet

    static let `default` = AssistantModel.haiku

    var id: Self { self }

    var displayName: String {
        switch self {
        case .haiku: "Haiku"
        case .sonnet: "Sonnet"
        }
    }

    /// What one question roughly costs: a few requests of ~10K tokens in (the
    /// household snapshot and tools) and a short answer out, at the API's price.
    var roughCost: String {
        switch self {
        case .haiku: "Fast, under 1¢ a question"
        case .sonnet: "Smarter, about 5¢ a question"
        }
    }

    /// The saved choice, or the default for anything else.
    static func current(in defaults: UserDefaults = .standard) -> AssistantModel {
        defaults.string(forKey: AssistantKey.model).flatMap(AssistantModel.init(rawValue:)) ?? .default
    }
}

/// Where the Worker is and the token that lets the app in, from Info.plist
/// (set by Config/Assistant.xcconfig). No token means not set up.
struct AssistantConfig: Equatable {
    let endpoint: URL?
    let identifyEndpoint: URL?
    let token: String?

    static let urlKey = "GHAssistantURL"
    static let tokenKey = "GHAssistantToken"
    /// What Secrets.example.xcconfig ships with; copying it unchanged isn't set up.
    static let placeholderToken = "paste-the-app-token-here"

    init(baseURL: URL?, token: String?) {
        identifyEndpoint = baseURL?.appendingPathComponent("identify")
        endpoint = baseURL?.appendingPathComponent("chat")
        let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.token = trimmed.isEmpty || trimmed == Self.placeholderToken || trimmed.hasPrefix("$(") ? nil : trimmed
    }

    var isConfigured: Bool { endpoint != nil && token != nil }

    static func fromBundle(_ bundle: Bundle = .main) -> AssistantConfig {
        let raw = (bundle.object(forInfoDictionaryKey: urlKey) as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let url = raw.hasPrefix("https://") ? URL(string: raw) : nil
        return AssistantConfig(baseURL: url, token: bundle.object(forInfoDictionaryKey: tokenKey) as? String)
    }

    /// This phone's `x-device-id`, made on first use.
    static func deviceID(in defaults: UserDefaults = .standard) -> String {
        if let id = defaults.string(forKey: AssistantKey.deviceID), !id.isEmpty { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: AssistantKey.deviceID)
        return id
    }
}
