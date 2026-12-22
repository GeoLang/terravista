import Foundation
import os

public struct OfflineRegion: Codable, Equatable, Sendable {
    public let name: String
    public let minLatitude: Double
    public let minLongitude: Double
    public let maxLatitude: Double
    public let maxLongitude: Double
    public let minZoom: Int
    public let maxZoom: Int
    public internal(set) var tileCount = 0
    public internal(set) var sizeBytes = 0

    // region.json has the same keys on Android, and neither stores the size
    private enum CodingKeys: String, CodingKey {
        case name, minLatitude, minLongitude, maxLatitude, maxLongitude, minZoom, maxZoom, tileCount
    }
}

public struct RegionEstimate: Equatable, Sendable {
    public let tileCount: Int
    public let estimatedBytes: Int
}

public let maxRegionTiles = 10_000

public enum RegionError: LocalizedError, Equatable {
    case coversNoTiles(name: String)
    case tooManyTiles(name: String, tileCount: Int)

    public var errorDescription: String? {
        switch self {
        case .coversNoTiles(let name):
            "region \"\(name)\" covers no tiles"
        case .tooManyTiles(let name, let tileCount):
            "region \"\(name)\" is \(tileCount) tiles, over the \(maxRegionTiles) limit"
        }
    }
}

@MainActor
public protocol RegionDownloadListener: AnyObject, Sendable {
    func onProgress(completed: Int, failed: Int, total: Int)
    func onFinished(region: OfflineRegion?)
}

public final class RegionDownload: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    init() {}

    public var isCancelled: Bool { cancelled.withLock { $0 } }

    public func cancel() {
        cancelled.withLock { $0 = true }
    }
}

final class RegionStore: Sendable {
    private static let metadataName = "region.json"
    private static let concurrentDownloads = 2
    private static let tilesPerProgressReport = 16

    private let root: URL
    private let fetch: FetchTile
    private let cachedDirectories = OSAllocatedUnfairLock<[URL]?>(initialState: nil)

    init(root: URL, fetch: @escaping FetchTile) {
        self.root = root
        self.fetch = fetch
    }

    func read(_ tile: SourceTile) -> Data? {
        for region in regionDirectories() {
            let directory = region.appendingPathComponent(tile.source)
            if let body = readTile(in: directory, tile.coordinate), tile.isReadable(body) {
                return body
            }
        }
        return nil
    }

    func regions() -> [OfflineRegion] {
        regionDirectories().compactMap(readMetadata)
    }

    func delete(name: String) -> Bool {
        let directory = root.appendingPathComponent(sourceKey(name))
        guard FileManager.default.fileExists(atPath: directory.path) else { return false }
        defer { forgetDirectories() }
        do {
            try FileManager.default.removeItem(at: directory)
            return true
        } catch {
            logger.warning("region \(name, privacy: .public) delete failed: \(error)")
            return false
        }
    }

    func download(
        _ region: OfflineRegion,
        tiles: [SourceTile],
        download: RegionDownload,
        listener: (any RegionDownloadListener)?
    ) async {
        let saved = await store(region, tiles: tiles, download: download, listener: listener)
        forgetDirectories()
        await listener?.onFinished(region: saved)
    }

    private func store(
        _ region: OfflineRegion,
        tiles: [SourceTile],
        download: RegionDownload,
        listener: (any RegionDownloadListener)?
    ) async -> OfflineRegion? {
        if tiles.isEmpty { return nil }
        do {
            try createRootOutsideBackup()
        } catch {
            logger.error("region \(region.name, privacy: .public) not saved: \(error)")
            return nil
        }

        let directory = root.appendingPathComponent(sourceKey(region.name))
        let stored = await withTaskGroup(of: Bool.self) { group in
            var waiting = tiles.makeIterator()
            func startNext() {
                guard !download.isCancelled, let tile = waiting.next() else { return }
                group.addTask { await self.store(tile, in: directory) }
            }
            for _ in 0..<Self.concurrentDownloads { startNext() }

            var completed = 0
            var failed = 0
            while let tileStored = await group.next() {
                if tileStored {
                    completed += 1
                    if completed % Self.tilesPerProgressReport == 0 {
                        await listener?.onProgress(
                            completed: completed, failed: failed, total: tiles.count)
                    }
                } else {
                    failed += 1
                }
                startNext()
            }
            await listener?.onProgress(completed: completed, failed: failed, total: tiles.count)
            return completed
        }
        if download.isCancelled { return nil }

        var saved = region
        saved.tileCount = stored
        do {
            try writeMetadata(saved, in: directory)
        } catch {
            logger.error("region \(region.name, privacy: .public) not saved: \(error)")
            return nil
        }
        saved.sizeBytes = directorySize(directory)
        return saved
    }

    private func store(_ tile: SourceTile, in directory: URL) async -> Bool {
        let source = directory.appendingPathComponent(tile.source)
        if let body = readTile(in: source, tile.coordinate), tile.isReadable(body) { return true }
        guard let body = await fetchReadable(tile, with: fetch) else { return false }
        return writeTile(in: source, tile.coordinate, body)
    }

    private func regionDirectories() -> [URL] {
        cachedDirectories.withLock { directories in
            if let directories { return directories }
            guard FileManager.default.fileExists(atPath: root.path) else { return [] }
            do {
                let found = try FileManager.default
                    .contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                    .filter(\.hasDirectoryPath)
                directories = found
                return found
            } catch {
                logger.warning("region list failed: \(error)")
                return []
            }
        }
    }

    private func forgetDirectories() {
        cachedDirectories.withLock { $0 = nil }
    }

    private func writeMetadata(_ region: OfflineRegion, in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(region)
            .write(to: directory.appendingPathComponent(Self.metadataName), options: .atomic)
    }

    private func createRootOutsideBackup() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var root = root
        try root.setResourceValues(values)
    }

    private func readMetadata(in directory: URL) -> OfflineRegion? {
        let file = directory.appendingPathComponent(Self.metadataName)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            var region = try JSONDecoder().decode(OfflineRegion.self, from: Data(contentsOf: file))
            region.sizeBytes = directorySize(directory)
            return region
        } catch {
            logger.warning("region metadata \(file.path, privacy: .public) failed: \(error)")
            return nil
        }
    }
}
