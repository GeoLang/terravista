import Foundation
import TerraVistaFFI
import os

let logger = Logger(subsystem: "dev.geolang.terravista", category: "TerraVista")

struct TileFetcher: Sendable {
    private static let requestTimeout: TimeInterval = 15

    // openstreetmap.org answers 403 to the default user agent
    private static let userAgent =
        "TerraVista/\(takeString(tv_version())!) (+https://github.com/GeoLang/terravista)"

    func get(_ address: String) async throws -> Data? {
        guard let url = URL(string: address) else { throw URLError(.badURL) }
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: Self.requestTimeout)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let (body, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode
        guard status == 200 else {
            logger.warning("HTTP \(status ?? 0) for \(address, privacy: .public)")
            return nil
        }
        return body
    }
}
