import Foundation

/// Sends one HTTP request. A protocol so tests can answer without a network.
protocol AssistantTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionTransport: AssistantTransport {
    var session: URLSession = .shared

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

/// The Worker's answer to `/chat`: the model's content blocks, kept as JSON
/// so they go back unchanged, and why it stopped.
struct AssistantReply: Equatable {
    let content: [JSONValue]
    let stopReason: String
    let model: String?

    /// The visible text, joined.
    var text: String {
        content.compactMap { $0["type"]?.string == "text" ? $0["text"]?.string : nil }
            .joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var toolUses: [ToolUse] {
        content.compactMap { block in
            guard block["type"]?.string == "tool_use", let id = block["id"]?.string, let name = block["name"]?.string else { return nil }
            return ToolUse(id: id, name: name, input: block["input"] ?? .object([:]))
        }
    }
}

/// One `tool_use` block from the model.
struct ToolUse: Equatable {
    let id: String
    let name: String
    let input: JSONValue
}

/// Why a request didn't get an answer, each with the one line the chat shows.
enum AssistantError: Error, Equatable {
    case notConfigured
    case offline
    case unavailable
    case refused
    case rateLimited
    case unauthorized
    case badRequest(String)
    case unexpected(Int)

    var friendlyLine: String {
        switch self {
        case .notConfigured: "The assistant isn't set up on this build yet."
        case .offline: "You're offline. Try again when you're back online."
        case .unavailable: "AI's tapped out for now. Try again in a bit."
        case .refused: "Can't help with that one. Try asking another way."
        case .rateLimited: "Slow down a sec, then try again."
        case .unauthorized: "The assistant isn't set up right on this build (the app token was turned down)."
        case .badRequest, .unexpected: "Something went wrong with that one. Try again."
        }
    }
}

/// Talks to the Worker's `/chat`. Knows the wire format and nothing about the
/// household.
struct AssistantClient {
    let config: AssistantConfig
    let transport: AssistantTransport
    let deviceID: String
    var timeout: TimeInterval = 60

    private struct Body<Snapshot: Encodable>: Encodable {
        let model: String
        let snapshot: Snapshot
        let messages: [JSONValue]
    }

    private struct Wire: Decodable {
        let content: [JSONValue]
        let stop_reason: String?
        let model: String?
    }

    func makeRequest<Snapshot: Encodable>(model: AssistantModel, snapshot: Snapshot, messages: [JSONValue]) throws -> URLRequest {
        guard let endpoint = config.endpoint, let token = config.token else { throw AssistantError.notConfigured }
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(token, forHTTPHeaderField: "x-greenhouse-token")
        request.setValue(deviceID, forHTTPHeaderField: "x-device-id")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        request.httpBody = try encoder.encode(Body(model: model.rawValue, snapshot: snapshot, messages: messages))
        return request
    }

    func send<Snapshot: Encodable>(model: AssistantModel, snapshot: Snapshot, messages: [JSONValue]) async throws -> AssistantReply {
        let request = try makeRequest(model: model, snapshot: snapshot, messages: messages)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as URLError {
            throw Self.map(error)
        } catch let error as AssistantError {
            throw error
        } catch {
            throw AssistantError.offline
        }
        return try Self.decode(data, status: response.statusCode)
    }

    static func decode(_ data: Data, status: Int) throws -> AssistantReply {
        switch status {
        case 200:
            guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { throw AssistantError.unexpected(status) }
            return AssistantReply(content: wire.content, stopReason: wire.stop_reason ?? "end_turn", model: wire.model)
        case 400:
            let reason = (try? JSONDecoder().decode(JSONValue.self, from: data))?["error"]?.string ?? "bad request"
            throw AssistantError.badRequest(reason)
        case 401: throw AssistantError.unauthorized
        case 422: throw AssistantError.refused
        case 429: throw AssistantError.rateLimited
        case 503: throw AssistantError.unavailable
        default: throw AssistantError.unexpected(status)
        }
    }

    static func map(_ error: URLError) -> AssistantError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
             .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            .offline
        default:
            .unavailable
        }
    }
}
