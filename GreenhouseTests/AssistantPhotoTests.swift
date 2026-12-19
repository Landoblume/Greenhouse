import UIKit
import XCTest
@testable import Greenhouse

@MainActor
final class AssistantPhotoTests: XCTestCase {
    private func image() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 1600, height: 1200), format: format).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 1600, height: 1200))
        }
    }

    func testAttachmentFitsBudget() throws {
        let photo = try XCTUnwrap(PhotoAttachment(image: image()))
        let data = try XCTUnwrap(Data(base64Encoded: photo.base64))
        XCTAssertLessThanOrEqual(data.count, 300_000)
        XCTAssertEqual(UIImage(data: data)?.cgImage?.width, 1024)
        XCTAssertEqual(photo.mediaType, "image/jpeg")
    }

    func testStagedPhotoAndHistory() async throws {
        let store = TestStore()
        let transport = FakeTransport([FakeTransport.text("Healthy."), FakeTransport.text("Also healthy.")])
        let config = AssistantConfig(baseURL: URL(string: "https://assistant.example.invalid"), token: "test-token")
        let session = AssistantSession(config: config, transport: transport, persistence: store.persistence)
        let data = try XCTUnwrap(image().pngData())
        session.stage(photo: data, plantName: "Fern")
        XCTAssertTrue(session.canSend)
        await session.send()
        XCTAssertNil(session.pendingPhoto)
        let first = try XCTUnwrap(transport.messages(0).first)
        XCTAssertTrue(AssistantSession.isUserText(first))
        let blocks = try XCTUnwrap(first["content"]?.array)
        XCTAssertEqual(blocks.first?["type"], "image")
        XCTAssertEqual(blocks.first?["source"]?["type"], "base64")
        XCTAssertEqual(blocks.first?["source"]?["media_type"], "image/jpeg")
        XCTAssertEqual(blocks.last?["text"], "This is Fern. What do you see?")

        session.stage(photo: data, plantName: nil)
        session.draft = "And this?"
        await session.send()
        let history = transport.messages(1)
        XCTAssertEqual(history.first?["content"]?.array?.first?["text"], "[photo sent earlier]")
        XCTAssertEqual(history.last?["content"]?.array?.first?["type"], "image")
        XCTAssertEqual(history.last?["content"]?.array?.last?["text"], "And this?")
    }
}
