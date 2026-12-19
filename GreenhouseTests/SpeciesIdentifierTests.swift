import UIKit
import XCTest
@testable import Greenhouse

final class SpeciesIdentifierTests: XCTestCase {
    private let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { _ in }

    private func identifier(_ transport: FakeTransport) -> SpeciesIdentifier {
        SpeciesIdentifier(config: AssistantConfig(baseURL: URL(string: "https://example.org"), token: "test"),
                          transport: transport, deviceID: "device")
    }

    func testRequestAndCandidates() async throws {
        let transport = FakeTransport([.json(200, ["candidates": .array([
            ["latin": "Aloe vera", "common": "Aloe", "confidence": "high"]
        ])])])
        let result = try await identifier(transport).identify(image, model: .sonnet)
        XCTAssertEqual(result.candidates.first?.latin, "Aloe vera")
        XCTAssertEqual(result.candidates.first?.confidence, .high)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.url?.path, "/identify")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "content-type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-greenhouse-token"), "test")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-device-id"), "device")
        let body = try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(request.httpBody))
        XCTAssertEqual(body["model"]?.string, "sonnet")
        XCTAssertEqual(body["image"]?["media_type"]?.string, "image/jpeg")
        let encoded = try XCTUnwrap(body["image"]?["data"]?.string)
        XCTAssertLessThanOrEqual(encoded.count, 400_000)
        XCTAssertNotNil(UIImage(data: try XCTUnwrap(Data(base64Encoded: encoded))))
    }

    func testEmpty() async throws {
        let transport = FakeTransport([.json(200, ["candidates": .array([]), "note": "Try again."])])
        let result = try await identifier(transport).identify(image)
        XCTAssertTrue(result.candidates.isEmpty)
        XCTAssertEqual(result.note, "Try again.")
    }

    func testErrors() async {
        let transport = FakeTransport([.json(429, .null), .json(503, .null), .failure(URLError(.notConnectedToInternet))])
        for expected in [AssistantError.rateLimited, .unavailable, .offline] {
            do {
                _ = try await identifier(transport).identify(image)
                XCTFail("Expected an error")
            } catch {
                XCTAssertEqual(error as? AssistantError, expected)
            }
        }
    }
}
