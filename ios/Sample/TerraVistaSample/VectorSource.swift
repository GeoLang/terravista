import Foundation

struct VectorSource: Equatable, Sendable {
    let name: String
    let tileUrlTemplate: String
    let tilesetMaxZoom: Int
    let attribution: String
}

enum VectorSourceError: Error {
    case badStatus(Int)
    case unusable(String)
}

private struct TileJson: Decodable {
    let name: String?
    let tiles: [String]?
    let maxzoom: Int?
    let attribution: String?
}

func fetchVectorSource(from tileJsonUrl: URL) async throws -> VectorSource {
    let (body, response) = try await URLSession.shared.data(from: tileJsonUrl)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else { throw VectorSourceError.badStatus(status) }

    let document = try JSONDecoder().decode(TileJson.self, from: body)
    guard let template = document.tiles?.first, let maxZoom = document.maxzoom,
        (1...24).contains(maxZoom)
    else { throw VectorSourceError.unusable("no tile url or no max zoom") }
    return VectorSource(
        name: document.name ?? "vector tiles",
        tileUrlTemplate: template,
        tilesetMaxZoom: maxZoom,
        attribution: document.attribution ?? "")
}
