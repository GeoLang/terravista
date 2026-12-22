import Foundation

struct TileCoordinate: Hashable, Sendable {
    let z: UInt8
    let x: UInt32
    let y: UInt32

    func parent(levelsUp: Int) -> TileCoordinate {
        TileCoordinate(z: z - UInt8(levelsUp), x: x >> levelsUp, y: y >> levelsUp)
    }
}

struct SourceTile: Sendable {
    let source: String
    let coordinate: TileCoordinate
    let url: String
    let isReadable: @Sendable (Data) -> Bool
}

struct LoadedTile: Sendable {
    let tile: SourceTile
    let body: Data
}

typealias FetchTile = @Sendable (String) async throws -> Data?

struct TileLoader: Sendable {
    let regionStore: RegionStore
    let tileStore: TileStore
    let fetch: FetchTile

    func loadFirstAvailable(_ tiles: [SourceTile]) async -> LoadedTile? {
        for tile in tiles {
            if let body = await load(tile) { return LoadedTile(tile: tile, body: body) }
        }
        return nil
    }

    private func load(_ tile: SourceTile) async -> Data? {
        if let body = regionStore.read(tile) { return body }
        if let body = tileStore.read(source: tile.source, tile.coordinate), tile.isReadable(body) {
            return body
        }
        guard let body = await fetchReadable(tile, with: fetch) else { return nil }
        tileStore.write(source: tile.source, tile.coordinate, body)
        return body
    }
}

func fetchReadable(_ tile: SourceTile, with fetch: FetchTile) async -> Data? {
    do {
        guard let body = try await fetch(tile.url) else { return nil }
        if tile.isReadable(body) { return body }
        logger.warning(
            "\(tile.url, privacy: .public) answered 200 with \(body.count) bytes that are not a tile")
    } catch {
        logger.warning("\(tile.url, privacy: .public) failed: \(error)")
    }
    return nil
}
