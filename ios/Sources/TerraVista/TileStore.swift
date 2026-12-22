import CryptoKit
import Foundation
import os

func sourceKey(_ template: String) -> String {
    Insecure.MD5.hash(data: Data(template.utf8))
        .prefix(8)
        .map { String(format: "%02x", $0) }
        .joined()
}

func tileFile(in directory: URL, _ coordinate: TileCoordinate) -> URL {
    directory.appendingPathComponent("\(coordinate.z)_\(coordinate.x)_\(coordinate.y)")
}

func readTile(in directory: URL, _ coordinate: TileCoordinate) -> Data? {
    let file = tileFile(in: directory, coordinate)
    do {
        return try Data(contentsOf: file)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
        return nil
    } catch {
        logger.warning("tile read \(file.path, privacy: .public) failed: \(error)")
        return nil
    }
}

func writeTile(in directory: URL, _ coordinate: TileCoordinate, _ body: Data) -> Bool {
    let file = tileFile(in: directory, coordinate)
    do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try body.write(to: file, options: .atomic)
        return true
    } catch {
        logger.warning("tile write \(file.path, privacy: .public) failed: \(error)")
        return false
    }
}

private struct StoredFile {
    let url: URL
    let sizeBytes: Int
    let modified: Date
}

private func storedFiles(under directory: URL) -> [StoredFile] {
    let keys: Set<URLResourceKey> = [
        .isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
    ]
    guard
        let entries = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: Array(keys))
    else { return [] }
    return entries.compactMap { entry in
        guard let url = entry as? URL,
            let values = try? url.resourceValues(forKeys: keys),
            values.isRegularFile == true,
            let sizeBytes = values.fileSize,
            let modified = values.contentModificationDate
        else { return nil }
        return StoredFile(url: url, sizeBytes: sizeBytes, modified: modified)
    }
}

func directorySize(_ directory: URL) -> Int {
    storedFiles(under: directory).reduce(0) { $0 + $1.sizeBytes }
}

final class TileStore: Sendable {
    // evicting to just under the cap evicts again on the next tile
    private static let evictToFraction = 0.9

    private struct Usage {
        var maxBytes: Int
        var totalBytes: Int?
    }

    private let root: URL
    private let usage: OSAllocatedUnfairLock<Usage>

    init(root: URL, maxBytes: Int) {
        self.root = root
        usage = OSAllocatedUnfairLock(initialState: Usage(maxBytes: maxBytes))
    }

    var maxBytes: Int {
        get { usage.withLock { $0.maxBytes } }
        set { usage.withLock { $0.maxBytes = newValue } }
    }

    var sizeBytes: Int {
        usage.withLock { usage in
            let totalBytes = usage.totalBytes ?? directorySize(root)
            usage.totalBytes = totalBytes
            return totalBytes
        }
    }

    func read(source: String, _ coordinate: TileCoordinate) -> Data? {
        let directory = root.appendingPathComponent(source)
        guard let body = readTile(in: directory, coordinate) else { return nil }
        let file = tileFile(in: directory, coordinate)
        do {
            try FileManager.default.setAttributes(
                [.modificationDate: Date()], ofItemAtPath: file.path)
        } catch {
            logger.warning("tile touch \(file.path, privacy: .public) failed: \(error)")
        }
        return body
    }

    func write(source: String, _ coordinate: TileCoordinate, _ body: Data) {
        let directory = root.appendingPathComponent(source)
        usage.withLock { usage in
            let bytesBefore = usage.totalBytes ?? directorySize(root)
            usage.totalBytes = bytesBefore
            let replacedBytes = readTile(in: directory, coordinate)?.count ?? 0
            guard writeTile(in: directory, coordinate, body) else { return }

            let bytesAfter = bytesBefore - replacedBytes + body.count
            usage.totalBytes =
                bytesAfter > usage.maxBytes
                ? evict(
                    from: bytesAfter,
                    to: Int(Double(usage.maxBytes) * Self.evictToFraction))
                : bytesAfter
        }
    }

    private func evict(from totalBytes: Int, to targetBytes: Int) -> Int {
        var remainingBytes = totalBytes
        for file in storedFiles(under: root).sorted(by: { $0.modified < $1.modified }) {
            if remainingBytes <= targetBytes { break }
            do {
                try FileManager.default.removeItem(at: file.url)
                remainingBytes -= file.sizeBytes
            } catch {
                logger.warning("tile evict \(file.url.path, privacy: .public) failed: \(error)")
            }
        }
        return remainingBytes
    }
}
