import Foundation

struct SpeciesCandidate: Decodable {
    enum Confidence: String, Decodable { case high, medium, low }

    let latin: String
    let common: String
    let cultivar: String?
    let confidence: Confidence
}

struct SpeciesMatch {
    let species: Species?
    let latin: String

    init(_ candidate: SpeciesCandidate, catalog: SpeciesCatalog = .shared) {
        let normalize = SpeciesCatalog.normalize
        let name = candidate.latin
        let full = candidate.cultivar.map { "\(name) '\($0)'" } ?? name
        latin = full
        let base = name.split(whereSeparator: { $0.isWhitespace }).prefix(2).joined(separator: " ")
        for query in [full, name, base] {
            let key = normalize(query)
            if let hit = catalog.species.first(where: { normalize($0.latin) == key }) {
                species = hit
                return
            }
        }
        species = normalize(candidate.common).isEmpty ? nil : catalog.search(candidate.common).first
    }
}
