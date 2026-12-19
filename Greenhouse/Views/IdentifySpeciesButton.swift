import PhotosUI
import SwiftUI

struct IdentifySpeciesButton: View {
    @Binding var image: UIImage?
    @Binding var photoDate: Date?
    let choose: () -> Void
    let select: (Species?, String) -> Void

    @State private var camera = false
    @State private var shot: UIImage?
    @State private var library = false
    @State private var item: PhotosPickerItem?
    @State private var working = false
    @State private var report: SpeciesReport?
    @State private var message: String?
    @State private var notice: String?

    var body: some View {
        if AssistantConfig.fromBundle().isConfigured {
            Group {
                if working {
                    HStack {
                        ProgressView()
                        Text("Looking…")
                    }
                } else if let report {
                    results(report)
                } else if let image {
                    Button("Identify from photo", systemImage: "leaf") { identify(image) }
                } else {
                    Menu("Identify from photo", systemImage: "leaf") {
                        if UIImagePickerController.isSourceTypeAvailable(.camera) {
                            Button("Take photo", systemImage: "camera") { camera = true }
                        }
                        Button("Choose from library", systemImage: "photo") { library = true }
                    }
                    .fullScreenCover(isPresented: $camera, onDismiss: {
                        if let shot {
                            usePhoto(shot, date: nil)
                            self.shot = nil
                        }
                    }) {
                        CameraPicker(image: $shot) { notice = $0 }.ignoresSafeArea()
                    }
                    .photosPicker(isPresented: $library, selection: $item, matching: .images)
                    .task(id: item) {
                        guard let item else { return }
                        guard let data = try? await item.loadTransferable(type: Data.self),
                              let picked = UIImage(data: data) else {
                            message = "Couldn't open that photo. Try another one."
                            self.item = nil
                            return
                        }
                        guard !Task.isCancelled else { return }
                        self.item = nil
                        usePhoto(picked, date: PlantPhotos.captureDate(from: data))
                    }
                }
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder
    private func results(_ result: SpeciesReport) -> some View {
        if result.candidates.isEmpty {
            Text(result.note ?? "Couldn't tell from that photo. Try one with the leaves in focus, or pick it yourself.")
            Button("Try again") {
                report = nil
                if let image { identify(image) }
            }
        } else {
            ForEach(Array(result.candidates.prefix(3).enumerated()), id: \.offset) { _, candidate in
                let match = SpeciesMatch(candidate)
                Button {
                    report = nil
                    select(match.species, match.latin)
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(candidate.common)
                            Text(match.latin).italic().font(.subheadline)
                        }
                        Spacer()
                        Text(confidence(candidate.confidence)).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        Button(result.candidates.isEmpty ? "Choose species…" : "None of these") {
            report = nil
            choose()
        }
        .onChange(of: image) { _, _ in report = nil }
    }

    private func confidence(_ value: SpeciesCandidate.Confidence) -> String {
        switch value {
        case .high: "likely"
        case .medium: "maybe"
        case .low: "less likely"
        }
    }

    private func usePhoto(_ photo: UIImage, date: Date?) {
        guard image == nil else { return }
        image = photo
        photoDate = date
        identify(photo)
    }

    private func identify(_ photo: UIImage) {
        working = true
        message = nil
        Task {
            defer { working = false }
            do {
                let result = try await SpeciesIdentifier().identify(photo)
                if image === photo { report = result }
            } catch {
                message = ((error as? AssistantError) ?? .unavailable).friendlyLine
            }
        }
    }
}
