import XCTest
@testable import Greenhouse

/// The wire to the Worker: request shape, status mapping, config, and JSON
/// that round-trips unchanged.
final class AssistantClientTests: XCTestCase {
    private let config = AssistantConfig(baseURL: URL(string: "https://assistant.example.invalid"), token: "test-token")

    func testRequestShape() throws {
        let client = AssistantClient(config: config, transport: FakeTransport(), deviceID: "device-123")
        let request = try client.makeRequest(model: .sonnet, snapshot: ["today": "2026-12-02"] as JSONValue,
                                             messages: [["role": "user", "content": "Hi"]])
        XCTAssertEqual(request.url?.absoluteString, "https://assistant.example.invalid/chat")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-greenhouse-token"), "test-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-device-id"), "device-123")
        XCTAssertEqual(request.value(forHTTPHeaderField: "content-type"), "application/json")
        let body = try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(request.httpBody))
        XCTAssertEqual(body, ["model": "sonnet", "snapshot": ["today": "2026-12-02"], "messages": [["role": "user", "content": "Hi"]]])
    }

    func testStatusMapping() {
        func error(_ status: Int, _ body: String = "{}") -> AssistantError? {
            do {
                _ = try AssistantClient.decode(Data(body.utf8), status: status)
                return nil
            } catch {
                return error as? AssistantError
            }
        }
        XCTAssertEqual(error(400, #"{"error":"too_many_tool_rounds"}"#), .badRequest("too_many_tool_rounds"))
        XCTAssertEqual(error(401), .unauthorized)
        XCTAssertEqual(error(422, #"{"code":"refused"}"#), .refused)
        XCTAssertEqual(error(429, #"{"code":"rate_limited"}"#), .rateLimited)
        XCTAssertEqual(error(503, #"{"code":"ai_unavailable"}"#), .unavailable)
        XCTAssertEqual(error(500), .unexpected(500))
        XCTAssertEqual(error(200, "not json"), .unexpected(200))

        let reply = try? AssistantClient.decode(Data(#"{"content":[{"type":"text","text":"Hi"}],"stop_reason":"end_turn","model":"m"}"#.utf8), status: 200)
        XCTAssertEqual(reply?.text, "Hi")
        XCTAssertEqual(reply?.stopReason, "end_turn")

        XCTAssertEqual(AssistantClient.map(URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(AssistantClient.map(URLError(.networkConnectionLost)), .offline)
        XCTAssertEqual(AssistantClient.map(URLError(.timedOut)), .unavailable)
    }

    func testConfig() {
        XCTAssertTrue(config.isConfigured)
        XCTAssertFalse(AssistantConfig(baseURL: nil, token: "t").isConfigured)
        XCTAssertFalse(AssistantConfig(baseURL: URL(string: "https://x.invalid"), token: nil).isConfigured)
        XCTAssertFalse(AssistantConfig(baseURL: URL(string: "https://x.invalid"), token: "  ").isConfigured)
        XCTAssertFalse(AssistantConfig(baseURL: URL(string: "https://x.invalid"), token: AssistantConfig.placeholderToken).isConfigured)
        XCTAssertFalse(AssistantConfig(baseURL: URL(string: "https://x.invalid"), token: "$(GH_ASSISTANT_TOKEN)").isConfigured)

        // Info.plist gets the Worker URL from Config/Assistant.xcconfig, slashes intact.
        XCTAssertEqual(AssistantConfig.fromBundle().endpoint?.absoluteString,
                       "https://greenhouse-ai.greenhouse-ai.workers.dev/chat")
    }

    func testDeviceIDIsMadeOnceAndKept() {
        let defaults = UserDefaults(suiteName: "AssistantClientTests.\(UUID().uuidString)")!
        let first = AssistantConfig.deviceID(in: defaults)
        XCTAssertNotNil(UUID(uuidString: first))
        XCTAssertEqual(AssistantConfig.deviceID(in: defaults), first)
    }

    func testModelSetting() {
        let defaults = UserDefaults(suiteName: "AssistantClientTests.\(UUID().uuidString)")!
        XCTAssertEqual(AssistantModel.current(in: defaults), .haiku)
        defaults.set("sonnet", forKey: AssistantKey.model)
        XCTAssertEqual(AssistantModel.current(in: defaults), .sonnet)
        defaults.set("gpt", forKey: AssistantKey.model)
        XCTAssertEqual(AssistantModel.current(in: defaults), .haiku)
        XCTAssertEqual(AssistantModel.allCases.map(\.displayName), ["Haiku", "Sonnet"])
        XCTAssertTrue(AssistantModel.allCases.allSatisfy { $0.roughCost.contains("¢") })
    }

    // MARK: JSON

    func testJSONRoundTripsUnchanged() throws {
        let raw = #"{"a":1,"b":2.5,"c":true,"d":null,"e":[1,"x",false],"f":{"g":"h"},"max_tokens":0}"#
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8))
        XCTAssertEqual(value["a"], .int(1))
        XCTAssertEqual(value["b"], .double(2.5))
        XCTAssertEqual(value["c"], .bool(true))
        XCTAssertEqual(value["d"], .null)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(String(data: try encoder.encode(value), encoding: .utf8), raw)
    }

    func testToolInputReaders() throws {
        let input: JSONValue = ["refs": ["t1", "t2"], "days": 3, "whole": 4.0, "half": 2.5, "unit": "week",
                                "once": "once", "flag": true, "name": "  Mist  ", "blank": " ", "cost": 12.5]
        XCTAssertEqual(try input.requiredStringArray("refs"), ["t1", "t2"])
        XCTAssertEqual(try input.requiredInt("days", in: 1...30), 3)
        XCTAssertEqual(try input.requiredInt("whole", in: 1...30), 4)
        XCTAssertThrowsError(try input.requiredInt("half", in: 1...30))
        XCTAssertThrowsError(try input.requiredInt("days", in: 5...30))
        XCTAssertEqual(try input.requiredUnit(), .week)
        XCTAssertThrowsError(try input.requiredUnit("once"))
        XCTAssertTrue(try input.requiredBool("flag"))
        XCTAssertEqual(try input.requiredString("name"), "Mist")
        XCTAssertThrowsError(try input.requiredString("blank"))
        XCTAssertNil(input.optionalString("blank"))
        XCTAssertEqual(try input.requiredNumber("cost"), 12.5)
        XCTAssertThrowsError(try input.requiredStringArray("missing")) { error in
            XCTAssertTrue((error as? ToolInputError)?.message.contains("missing") == true)
        }
        XCTAssertThrowsError(try (["refs": []] as JSONValue).requiredStringArray("refs"))
    }

    func testThrowingHandlerTurnsErrorsIntoResults() {
        let store = TestStore()
        let context = ToolContext(household: store.household, context: store.context, persistence: store.persistence,
                                  now: .now, calendar: .current, myName: "")
        let handler = WriteToolHandler(name: "needs_task") { input, refs, context in
            _ = try refs.requireTask(try input.requiredString("task_ref"), in: context.context)
            return []
        }
        switch handler.propose(["task_ref": "t5"], RefTable(), context) {
        case .failure(let error): XCTAssertEqual(error, RefTable.unknown("t5", .task))
        case .success: XCTFail("should fail")
        }
    }
}
