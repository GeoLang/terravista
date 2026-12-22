import Foundation
import XCTest
import os

final class MockTileServer: URLProtocol {
    // nil is a 404 and an error is a failed connection
    typealias Answer = @Sendable (String) throws -> Data?

    private struct State {
        var answers: [String: Answer] = [:]
        var requests: [URLRequest] = []
    }

    private static let host = "tiles.test"
    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let isRegistered = URLProtocol.registerClass(MockTileServer.self)

    static func serve(_ source: TestSource, _ answer: @escaping Answer) {
        precondition(isRegistered)
        state.withLock { $0.answers[source.name] = answer }
    }

    static func requests(to source: TestSource) -> [URLRequest] {
        state.withLock { $0.requests }.filter { sourceName(of: $0) == source.name }
    }

    private static func sourceName(of request: URLRequest) -> String {
        request.url!.pathComponents[1]
    }

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.host == host
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = request
        let answer = Self.state.withLock { state in
            state.requests.append(request)
            return state.answers[Self.sourceName(of: request)]!
        }
        do {
            let body = try answer(TestSource.tile(of: request))
            let response = HTTPURLResponse(
                url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil,
                headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body ?? Data())
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

struct TestSource: Sendable {
    let name = UUID().uuidString

    var template: String { "https://tiles.test/\(name)/{z}/{x}/{y}" }

    static func tile(of request: URLRequest) -> String {
        request.url!.pathComponents.dropFirst(2).joined(separator: "/")
    }
}

func fixture(_ name: String) throws -> Data {
    try Data(contentsOf: Bundle.module.bundleURL.appendingPathComponent("Fixtures/\(name)"))
}

struct TimedOut: Error {
    let waitingFor: String
}

@MainActor
func waitUntil(_ description: String, condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(20)
    while !condition() {
        if Date() > deadline { throw TimedOut(waitingFor: description) }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
}
