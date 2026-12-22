import Foundation
import XCTest

@testable import TerraVista

final class TileLoaderTests: XCTestCase {
    private let errorPage = Data("<html>busy</html>".utf8)

    private struct Disk {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)

        var cache: URL { root.appendingPathComponent("cache") }
        var regions: URL { root.appendingPathComponent("regions") }
        var regionStore: RegionStore { RegionStore(root: regions, fetch: TileFetcher().get) }
        var loader: TileLoader {
            TileLoader(
                regionStore: regionStore,
                tileStore: TileStore(root: cache, maxBytes: 1_000_000),
                fetch: TileFetcher().get)
        }
    }

    private func tile(
        _ source: TestSource, _ z: UInt8, _ x: UInt32, _ y: UInt32
    ) throws -> SourceTile {
        let image = try fixture("tile.png")
        return SourceTile(
            source: source.name,
            coordinate: TileCoordinate(z: z, x: x, y: y),
            url: "https://tiles.test/\(source.name)/\(z)/\(x)/\(y)",
            isReadable: { $0 == image })
    }

    func testAnErrorPageIsNotKeptAsATile() async throws {
        let source = TestSource()
        let disk = Disk()
        let tile = try tile(source, 3, 1, 2)
        let image = try fixture("tile.png")

        for body in [errorPage, Data()] {
            MockTileServer.serve(source) { _ in body }
            let loaded = await disk.loader.loadFirstAvailable([tile])
            XCTAssertNil(loaded)
        }

        MockTileServer.serve(source) { _ in image }
        let fetched = await disk.loader.loadFirstAvailable([tile])
        XCTAssertEqual(fetched?.body, image)

        MockTileServer.serve(source) { _ in nil }
        let saved = await disk.loader.loadFirstAvailable([tile])
        XCTAssertEqual(saved?.body, image)
        XCTAssertEqual(MockTileServer.requests(to: source).count, 3)
    }

    func testAnErrorPageAlreadyOnDiskIsFetchedAgain() async throws {
        let source = TestSource()
        let disk = Disk()
        let tile = try tile(source, 3, 1, 2)
        let image = try fixture("tile.png")
        let directory = disk.cache.appendingPathComponent(source.name)
        XCTAssertTrue(writeTile(in: directory, tile.coordinate, errorPage))
        MockTileServer.serve(source) { _ in image }

        let loaded = await disk.loader.loadFirstAvailable([tile])

        XCTAssertEqual(loaded?.body, image)
        XCTAssertEqual(readTile(in: directory, tile.coordinate), image)
    }

    func testATileIsStoredUnderTheSourceItWasRequestedFrom() async throws {
        let streets = TestSource()
        let satellite = TestSource()
        let disk = Disk()
        let image = try fixture("tile.png")
        MockTileServer.serve(streets) { _ in image }
        MockTileServer.serve(satellite) { _ in nil }

        let loaded = await disk.loader.loadFirstAvailable([try tile(streets, 3, 1, 2)])
        let other = await disk.loader.loadFirstAvailable([try tile(satellite, 3, 1, 2)])

        XCTAssertEqual(loaded?.tile.source, streets.name)
        XCTAssertNil(other)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: disk.cache.path), [streets.name])
    }

    func testASavedParentStandsInForATileNothingServes() async throws {
        let source = TestSource()
        let disk = Disk()
        let parent = try tile(source, 14, 8, 5)
        XCTAssertTrue(
            writeTile(
                in: disk.cache.appendingPathComponent(source.name), parent.coordinate,
                try fixture("tile.png")))
        MockTileServer.serve(source) { _ in nil }

        let loaded = await disk.loader.loadFirstAvailable([
            try tile(source, 16, 33, 22), try tile(source, 15, 16, 11), parent,
        ])

        XCTAssertEqual(loaded?.tile.coordinate, parent.coordinate)
        XCTAssertEqual(
            MockTileServer.requests(to: source).map(TestSource.tile), ["16/33/22", "15/16/11"])
    }

    func testAParentIsReadFromDiskWithNoNetwork() async throws {
        let source = TestSource()
        let disk = Disk()
        let parent = try tile(source, 14, 8, 5)
        XCTAssertTrue(
            writeTile(
                in: disk.cache.appendingPathComponent(source.name), parent.coordinate,
                try fixture("tile.png")))
        MockTileServer.serve(source) { _ in throw URLError(.notConnectedToInternet) }

        let loaded = await disk.loader.loadFirstAvailable([try tile(source, 15, 16, 11), parent])

        XCTAssertEqual(loaded?.tile.coordinate, parent.coordinate)
    }

    func testARegionDoesNotSaveAnErrorPage() async throws {
        let source = TestSource()
        let disk = Disk()
        let served = try tile(source, 1, 0, 0)
        let broken = try tile(source, 1, 1, 0)
        let image = try fixture("tile.png")
        let errorPage = errorPage
        MockTileServer.serve(source) { $0 == "1/0/0" ? image : errorPage }
        let region = OfflineRegion(
            name: "home", minLatitude: 0, minLongitude: -180, maxLatitude: 85, maxLongitude: 180,
            minZoom: 1, maxZoom: 1)

        let store = disk.regionStore
        await store.download(
            region, tiles: [served, broken], download: RegionDownload(), listener: nil)

        XCTAssertEqual(store.regions().map(\.tileCount), [1])
        XCTAssertEqual(store.read(served), image)
        XCTAssertNil(store.read(broken))
    }

    func testRequestsNameTheLibraryInTheUserAgent() async throws {
        let source = TestSource()
        MockTileServer.serve(source) { _ in nil }

        _ = await Disk().loader.loadFirstAvailable([try tile(source, 0, 0, 0)])

        let userAgent = MockTileServer.requests(to: source).first?
            .value(forHTTPHeaderField: "User-Agent")
        XCTAssertTrue(userAgent?.hasPrefix("TerraVista/") == true, "\(userAgent ?? "none")")
    }

    func testWritesPastTheCapEvictTheLeastRecentlyReadTiles() throws {
        let root = Disk().cache
        let store = TileStore(root: root, maxBytes: 10_000)
        let body = Data(repeating: 1, count: 1_000)
        let coordinates = (0..<11).map { TileCoordinate(z: 4, x: $0, y: 0) }
        for (index, coordinate) in coordinates.dropLast().enumerated() {
            store.write(source: "osm", coordinate, body)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: Double(index) - 100)],
                ofItemAtPath: tileFile(in: root.appendingPathComponent("osm"), coordinate).path)
        }
        XCTAssertEqual(store.sizeBytes, 10_000)
        XCTAssertNotNil(store.read(source: "osm", coordinates[0]))

        store.write(source: "osm", coordinates[10], body)

        XCTAssertEqual(store.sizeBytes, 9_000)
        let evicted = coordinates.filter { store.read(source: "osm", $0) == nil }
        XCTAssertEqual(evicted, [coordinates[1], coordinates[2]])
    }
}
