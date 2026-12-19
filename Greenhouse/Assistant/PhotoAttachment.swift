import UIKit

struct PhotoAttachment {
    let base64: String
    let mediaType = "image/jpeg"
    let thumbnail: UIImage
    let plantName: String?

    init?(image: UIImage, plantName: String? = nil) {
        let edge = max(image.size.width, image.size.height)
        guard edge > 0 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func resized(_ limit: CGFloat) -> UIImage {
            let scale = min(image.scale, limit / edge)
            let size = CGSize(width: max(1, floor(image.size.width * scale)),
                              height: max(1, floor(image.size.height * scale)))
            return UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
        }

        for limit: CGFloat in [1024, 768, 512] {
            let scaled = resized(limit)
            for quality: CGFloat in [0.7, 0.55, 0.4, 0.25] {
                if let data = scaled.jpegData(compressionQuality: quality), data.count <= 300_000 {
                    base64 = data.base64EncodedString()
                    thumbnail = resized(240)
                    self.plantName = plantName
                    return
                }
            }
        }
        return nil
    }

    func content(text: String) -> JSONValue {
        let prefix = plantName.map { "This is \($0). " } ?? ""
        let source: JSONValue = ["type": "base64", "media_type": .string(mediaType), "data": .string(base64)]
        return .array([["type": "image", "source": source], ["type": "text", "text": .string(prefix + text)]])
    }
}
