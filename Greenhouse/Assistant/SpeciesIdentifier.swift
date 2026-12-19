import UIKit

struct SpeciesReport: Decodable {
    let candidates: [SpeciesCandidate]
    let note: String?
}

struct SpeciesIdentifier {
    var config = AssistantConfig.fromBundle()
    var transport: AssistantTransport = URLSessionTransport()
    var deviceID = AssistantConfig.deviceID()

    func identify(_ image: UIImage, model: AssistantModel = .current()) async throws -> SpeciesReport {
        guard let endpoint = config.identifyEndpoint, let token = config.token else {
            throw AssistantError.notConfigured
        }
        guard let photo = PhotoAttachment(image: image) else { throw AssistantError.badRequest("Invalid photo") }
        var request = URLRequest(url: endpoint, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(token, forHTTPHeaderField: "x-greenhouse-token")
        request.setValue(deviceID, forHTTPHeaderField: "x-device-id")
        let body: JSONValue = [
            "model": .string(model.rawValue),
            "image": ["media_type": .string(photo.mediaType), "data": .string(photo.base64)]
        ]
        request.httpBody = try JSONEncoder().encode(body)
        do {
            let (data, response) = try await transport.send(request)
            if response.statusCode != 200 {
                // All worker routes share chat's HTTP error responses.
                _ = try AssistantClient.decode(data, status: response.statusCode)
            }
            guard let report = try? JSONDecoder().decode(SpeciesReport.self, from: data) else {
                throw AssistantError.unexpected(response.statusCode)
            }
            return report
        } catch let error as URLError {
            throw AssistantClient.map(error)
        } catch let error as AssistantError {
            throw error
        } catch {
            throw AssistantError.offline
        }
    }
}
