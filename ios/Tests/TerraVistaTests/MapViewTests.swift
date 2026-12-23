import SwiftUI
import UIKit
import XCTest

@testable import TerraVista

private let side = 200
private let tileColor: [UInt8] = [200, 40, 60]
private let backgroundColor: [UInt8] = [233, 229, 220]

@MainActor
final class MapViewTests: XCTestCase {
    private func makeMap(_ source: TestSource) -> MapView {
        let map = MapView(
            frame: CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)))
        map.contentScaleFactor = 2
        map.tileUrlTemplate = source.template
        map.setNeedsLayout()
        map.layoutIfNeeded()
        return map
    }

    private struct Picture {
        let bytes: [UInt8]

        func color(x: Int, y: Int) -> [UInt8] {
            let start = (y * side + x) * 4
            return Array(bytes[start..<start + 3])
        }

        func shows(_ expected: [UInt8], x: Int, y: Int) -> Bool {
            zip(color(x: x, y: y), expected).allSatisfy { abs(Int($0) - Int($1)) <= 3 }
        }
    }

    private func draw(_ map: MapView) -> Picture {
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.translateBy(x: 0, y: CGFloat(side))
            context.scaleBy(x: 1, y: -1)
            map.layer.render(in: context)
        }
        return Picture(bytes: bytes)
    }

    // MARK: - Drawing

    func testPixelsATileTurnsWithTheBearing() async throws {
        let source = TestSource()
        let image = try fixture("tile.png")
        MockTileServer.serve(source) { $0 == "2/2/1" ? image : nil }
        let map = makeMap(source)
        map.zoom = 1

        try await waitUntil("the north east tile") {
            draw(map).shows(tileColor, x: 150, y: 50)
        }
        let northUp = draw(map)
        for (x, y) in [(50, 50), (50, 150), (150, 150)] {
            XCTAssertTrue(
                northUp.shows(backgroundColor, x: x, y: y), "\(northUp.color(x: x, y: y))")
        }

        map.bearing = 90
        let eastUp = draw(map)
        XCTAssertTrue(
            eastUp.shows(tileColor, x: 50, y: 50), "\(eastUp.color(x: 50, y: 50))")
        XCTAssertTrue(
            eastUp.shows(backgroundColor, x: 150, y: 50), "\(eastUp.color(x: 150, y: 50))")
    }

    func testPixelsAParentTileStandsInForAMissingTile() async throws {
        let source = TestSource()
        let image = try fixture("tile.png")
        MockTileServer.serve(source) { $0 == "1/1/0" ? image : nil }
        let map = makeMap(source)
        map.zoom = 1

        try await waitUntil("the parent tile") { draw(map).shows(tileColor, x: 150, y: 50) }
        XCTAssertTrue(draw(map).shows(backgroundColor, x: 50, y: 50))
    }

    func testPixelsNoGapShowsBetweenTilesAtAFractionalZoom() async throws {
        let source = TestSource()
        let image = try fixture("tile.png")
        MockTileServer.serve(source) { _ in image }
        let map = makeMap(source)
        map.setCenter(latitude: 20, longitude: 33)
        map.zoom = 3.3

        try await waitUntil("every tile") {
            let picture = draw(map)
            return (0..<side).allSatisfy { y in
                (0..<side).allSatisfy { picture.shows(tileColor, x: $0, y: y) }
            }
        }
    }

    func testPixelsAStyledPolygonHasItsFillAndItsHole() async throws {
        let raster = TestSource()
        let vector = TestSource()
        let sample = try fixture("sample.mvt")
        MockTileServer.serve(raster) { _ in nil }
        MockTileServer.serve(vector) { _ in sample }
        let map = makeMap(raster)
        map.vectorTileUrlTemplate = vector.template
        map.setLayerStyle(
            layerName: "water", fillColor: UIColor(red: 0, green: 0, blue: 1, alpha: 1),
            strokeColor: .clear)
        // one unit of the sample tile is 2 pixels, and tile 2/2/2 starts at the centre
        map.maxTileZoom = 2
        map.zoom = 6

        try await waitUntil("the water ring") { draw(map).shows([0, 0, 255], x: 110, y: 140) }

        let picture = draw(map)
        XCTAssertTrue(
            picture.shows(backgroundColor, x: 170, y: 170), "\(picture.color(x: 170, y: 170))")
    }

    func testPixelsAStyleDocumentDrawsTheVectorTiles() async throws {
        let raster = TestSource()
        let vector = TestSource()
        let sample = try fixture("sample.mvt")
        MockTileServer.serve(raster) { _ in nil }
        MockTileServer.serve(vector) { _ in sample }
        let map = makeMap(raster)
        map.vectorTileUrlTemplate = vector.template
        map.maxTileZoom = 2
        map.zoom = 6
        try map.setStyle(
            """
            {"version": 8, "layers": [
                {"id": "ground", "type": "background", "paint": {"background-color": "#ff0000"}},
                {"id": "water", "type": "fill", "source": "map", "source-layer": "water",
                 "paint": {"fill-color": "#0000ff"}}
            ]}
            """)

        try await waitUntil("the water ring") { draw(map).shows([0, 0, 255], x: 110, y: 140) }

        let picture = draw(map)
        XCTAssertTrue(
            picture.shows([255, 0, 0], x: 170, y: 170), "\(picture.color(x: 170, y: 170))")
        XCTAssertFalse(
            map.setLayerStyle(layerName: "water", fillColor: .red, strokeColor: .clear))
    }

    func testAStyleThatCannotBeDrawnThrowsTheReason() {
        let map = makeMap(TestSource())
        XCTAssertThrowsError(
            try map.setStyle(
                #"{"layers": [{"id": "relief", "type": "hillshade", "source": "map"}]}"#)
        ) { error in
            XCTAssertTrue(
                error.localizedDescription.contains("relief"), error.localizedDescription)
        }
    }

    func testVisibleVectorLayersListTheLayersOfTheSource() async throws {
        let raster = TestSource()
        let vector = TestSource()
        let sample = try fixture("sample.mvt")
        MockTileServer.serve(raster) { _ in nil }
        MockTileServer.serve(vector) { _ in sample }
        let map = makeMap(raster)
        map.vectorTileUrlTemplate = vector.template

        try await waitUntil("the vector layers") {
            _ = draw(map)
            return map.visibleVectorLayers == ["places", "roads", "water"]
        }
    }

    func testTilesPastMaxTileZoomAreRequestedAtMaxTileZoom() async throws {
        let source = TestSource()
        let image = try fixture("tile.png")
        MockTileServer.serve(source) { _ in image }
        let map = makeMap(source)
        map.maxTileZoom = 3
        map.zoom = 10

        try await waitUntil("four tiles") {
            _ = draw(map)
            return MockTileServer.requests(to: source).count >= 4
        }
        let zooms = MockTileServer.requests(to: source).map { $0.url!.pathComponents[2] }
        XCTAssertEqual(Set(zooms), ["3"])
    }

    // MARK: - Touches

    private final class FakeTouch: UITouch {
        var point = CGPoint.zero

        override func location(in view: UIView?) -> CGPoint { point }
    }

    private func touch(x: CGFloat, y: CGFloat) -> FakeTouch {
        let touch = FakeTouch()
        touch.point = CGPoint(x: x, y: y)
        return touch
    }

    func testSpreadingTwoFingersZoomsInAsFarAsMaxZoom() {
        let map = makeMap(TestSource())
        map.zoom = 5
        let left = touch(x: 80, y: 100)
        let right = touch(x: 120, y: 100)
        map.touchesBegan([left, right], with: nil)

        left.point.x = 60
        right.point.x = 140
        map.touchesMoved([left, right], with: nil)
        XCTAssertEqual(map.zoom, 6, accuracy: 1e-9)

        map.maxZoom = 6.5
        left.point.x = 0
        right.point.x = 200
        map.touchesMoved([left, right], with: nil)
        XCTAssertEqual(map.zoom, 6.5)
    }

    func testTheRemainingFingerPansWithoutAJump() {
        let map = makeMap(TestSource())
        map.zoom = 5
        let first = touch(x: 60, y: 100)
        let second = touch(x: 140, y: 100)
        map.touchesBegan([first], with: nil)
        map.touchesBegan([second], with: nil)
        map.touchesEnded([first], with: nil)
        XCTAssertEqual(map.cameraPosition.longitude, 0)

        second.point.x = 150
        map.touchesMoved([second], with: nil)

        let worldPixels = 256 * 2 * pow(2, 5.0)
        XCTAssertEqual(map.cameraPosition.longitude, -20 * 360 / worldPixels, accuracy: 1e-9)
        XCTAssertEqual(map.zoom, 5)
    }

    // MARK: - Regions

    private final class RecordingListener: RegionDownloadListener {
        var isFinished = false
        var region: OfflineRegion?
        var completed = 0
        var total = 0

        func onProgress(completed: Int, failed: Int, total: Int) {
            self.completed = completed
            self.total = total
        }

        func onFinished(region: OfflineRegion?) {
            self.region = region
            isFinished = true
        }
    }

    private func downloadWorld(
        _ map: MapView, name: String, zooms: ClosedRange<Int>, listener: RecordingListener? = nil
    ) throws -> RegionDownload {
        try map.downloadRegion(
            name: name, minLatitude: -85, minLongitude: -180, maxLatitude: 85, maxLongitude: 180,
            minZoom: zooms.lowerBound, maxZoom: zooms.upperBound, listener: listener)
    }

    func testARegionIsStoredListedAndDeleted() async throws {
        let source = TestSource()
        let image = try fixture("tile.png")
        MockTileServer.serve(source) { _ in image }
        let map = makeMap(source)
        let name = UUID().uuidString
        let listener = RecordingListener()

        _ = try downloadWorld(map, name: name, zooms: 0...2, listener: listener)
        try await waitUntil("the download to finish") { listener.isFinished }

        XCTAssertEqual(listener.region?.tileCount, 21)
        XCTAssertEqual(listener.completed, 21)
        XCTAssertEqual(listener.total, 21)
        XCTAssertEqual(
            Set(MockTileServer.requests(to: source).map(TestSource.tile)).count, 21)
        let listed = map.regions().filter { $0.name == name }
        XCTAssertEqual(listed.map(\.tileCount), [21])
        XCTAssertEqual(listed.first?.sizeBytes, listener.region?.sizeBytes)
        XCTAssertGreaterThan(listed.first?.sizeBytes ?? 0, 21 * image.count)

        XCTAssertTrue(map.deleteRegion(name: name))
        XCTAssertTrue(map.regions().allSatisfy { $0.name != name })
        XCTAssertFalse(map.deleteRegion(name: name))
    }

    func testACancelledDownloadReportsNoRegion() async throws {
        let source = TestSource()
        let image = try fixture("tile.png")
        MockTileServer.serve(source) { _ in image }
        let map = makeMap(source)
        let name = UUID().uuidString
        let listener = RecordingListener()

        let download = try downloadWorld(map, name: name, zooms: 0...2, listener: listener)
        download.cancel()
        try await waitUntil("the download to finish") { listener.isFinished }

        XCTAssertNil(listener.region)
        XCTAssertLessThan(listener.completed, 21)
        XCTAssertTrue(map.regions().allSatisfy { $0.name != name })
    }

    func testARegionOverTheTileLimitThrows() {
        let map = makeMap(TestSource())
        XCTAssertThrowsError(try downloadWorld(map, name: "world", zooms: 0...8)) { error in
            XCTAssertEqual(
                error as? RegionError, .tooManyTiles(name: "world", tileCount: 87_381))
        }
    }

    // MARK: - Location and navigation

    private let route = Route(
        points: [
            RoutePoint(latitude: 51.500, longitude: -0.100),
            RoutePoint(latitude: 51.501, longitude: -0.100),
            RoutePoint(latitude: 51.502, longitude: -0.100),
            RoutePoint(latitude: 51.502, longitude: -0.098),
        ],
        steps: [
            RouteStep(instruction: "Head north", startIndex: 0, endIndex: 2),
            RouteStep(instruction: "Turn right", startIndex: 2, endIndex: 3),
        ])

    func testNavigationAdvancesThroughTheSteps() {
        let map = makeMap(TestSource())
        XCTAssertFalse(map.startNavigation(Route(points: [route.points[0]], steps: route.steps)))
        XCTAssertNil(map.updateNavigation(latitude: 51.5, longitude: -0.1))

        XCTAssertTrue(map.startNavigation(route))
        XCTAssertNil(map.navigationProgress)
        let start = map.updateNavigation(latitude: 51.500, longitude: -0.100)
        XCTAssertEqual(start?.status, .onRoute)
        XCTAssertEqual(start?.stepIndex, 0)
        XCTAssertEqual(start?.stepCount, 2)
        XCTAssertEqual(start?.instruction, "Head north")

        let turn = map.updateNavigation(latitude: 51.502, longitude: -0.100)
        XCTAssertEqual(turn?.stepIndex, 1)
        XCTAssertEqual(turn?.instruction, "Turn right")
        XCTAssertEqual(map.navigationProgress, turn)

        XCTAssertEqual(
            map.updateNavigation(latitude: 51.502, longitude: -0.098)?.status, .arrived)
        map.stopNavigation()
        XCTAssertNil(map.navigationProgress)
    }

    func testFollowCentresTheCameraOnTheUser() {
        let map = makeMap(TestSource())
        map.setUserLocation(latitude: 51.6, longitude: -0.2)
        XCTAssertEqual(map.cameraPosition.latitude, 0)

        map.trackingMode = .follow
        map.setUserLocation(latitude: 51.7, longitude: -0.3, bearingDegrees: 45)

        XCTAssertEqual(map.trackingMode, .follow)
        XCTAssertEqual(map.cameraPosition.latitude, 51.7)
        XCTAssertEqual(map.cameraPosition.longitude, -0.3)
        XCTAssertEqual(map.bearing, 0)
    }

    // MARK: - SwiftUI

    private final class CameraState: ObservableObject {
        @Published var camera = CameraPosition(latitude: 51.5, longitude: -0.1, zoom: 12, bearing: 30)
    }

    func testTheRepresentableMovesTheMapAndReportsItsMoves() async throws {
        let state = CameraState()
        let map = makeMap(TestSource())
        let representable = MapViewRepresentable(
            camera: ObservedObject(wrappedValue: state).projectedValue.camera,
            maxZoom: 14,
            tileUrlTemplate: TestSource().template)

        representable.apply(to: map)
        XCTAssertEqual(map.cameraPosition, state.camera)

        map.setCenter(latitude: 48.8, longitude: 2.3)
        XCTAssertEqual(state.camera.latitude, 48.8)

        state.camera.zoom = 16
        representable.apply(to: map)
        XCTAssertEqual(map.zoom, 14)
        try await waitUntil("the clamped zoom") { state.camera.zoom == 14 }
    }

    func testTheMapIsFreedWhenNothingHoldsIt() {
        weak var released: MapView?
        autoreleasepool {
            let map = makeMap(TestSource())
            released = map
        }
        XCTAssertNil(released)
    }
}
