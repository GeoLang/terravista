import TerraVistaFFI
import UIKit

private let maxDecodedTiles = 128
private let maxParentLevels = 4
private let deepestTileZoom = 22
private let locationBlue = CGColor(srgbRed: 66 / 255, green: 133 / 255, blue: 244 / 255, alpha: 1)

func takeString(_ owned: UnsafeMutablePointer<CChar>?) -> String? {
    guard let owned else { return nil }
    defer { tv_string_free(owned) }
    return String(cString: owned)
}

private func isImage(_ body: Data) -> Bool {
    UIImage(data: body) != nil
}

private func isVectorTile(_ body: Data) -> Bool {
    let scratch = tv_map_create(1, 1, 1)
    defer { tv_map_destroy(scratch) }
    return body.withUnsafeBytes {
        tv_vector_cache_put(
            scratch, 0, 0, 0, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
    }
}

private func isVisible(argb: UInt32) -> Bool {
    argb >> 24 > 0
}

private func color(argb: UInt32) -> CGColor {
    func channel(_ shift: UInt32) -> CGFloat { CGFloat((argb >> shift) & 0xFF) / 255 }
    return CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: channel(24))
}

private func argb(_ color: UIColor) -> UInt32 {
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    let converted = color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    precondition(converted, "\(color) has no red, green and blue components")
    // UIColor components go outside 0 to 1 for a wide gamut color
    func byte(_ component: CGFloat) -> UInt32 {
        UInt32((min(max(component, 0), 1) * 255).rounded())
    }
    return byte(alpha) << 24 | byte(red) << 16 | byte(green) << 8 | byte(blue)
}

public struct StyleError: LocalizedError, Equatable {
    public let message: String

    public var errorDescription: String? { message }
}

public final class MapView: UIView {
    public nonisolated static let defaultTileUrlTemplate =
        "https://tile.openstreetmap.org/{z}/{x}/{y}.png"

    static let tileCacheDirectory = URL.cachesDirectory.appendingPathComponent("terravista-tiles")
    static let regionDirectory = URL.applicationSupportDirectory
        .appendingPathComponent("terravista-regions")

    private struct ActiveTouch {
        let touch: UITouch
        let identifier: UInt64
    }

    private struct TileRequest: Hashable {
        let source: String
        let coordinate: TileCoordinate
    }

    private nonisolated(unsafe) let map: OpaquePointer = tv_map_create(1, 1, 1)
    private var viewportSize = CGSize.zero

    private let tileStore = TileStore(root: tileCacheDirectory, maxBytes: 512 * 1024 * 1024)
    private let regionStore = RegionStore(root: regionDirectory, fetch: TileFetcher().get)
    private var downloads: [RegionDownload] = []

    private var rasterSource = sourceKey(MapView.defaultTileUrlTemplate)
    private var vectorSource: String?
    private var inFlight: Set<TileRequest> = []
    private var vectorInFlight: Set<TileRequest> = []

    private var decoded: [TileCoordinate: UIImage] = [:]
    private var decodedByLastUse: [TileCoordinate] = []

    private var vectorCoordinates: [Float] = []
    private var vectorRings: [UInt32] = []

    private var activeTouches: [ActiveTouch] = []
    private var nextTouchIdentifier: UInt64 = 0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setUp()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        backgroundColor = UIColor(red: 233 / 255, green: 229 / 255, blue: 220 / 255, alpha: 1)
        isMultipleTouchEnabled = true
        tv_map_set_max_tile_zoom(map, UInt8(maxTileZoom))
        tv_map_set_tile_url(map, tileUrlTemplate)
    }

    deinit {
        for download in downloads { download.cancel() }
        tv_map_destroy(map)
    }

    // MARK: - Camera and sources

    public var maxZoom: Double = 18 {
        didSet { clampZoomIntoRange() }
    }

    public var minZoom: Double = 0 {
        didSet { clampZoomIntoRange() }
    }

    // tile.openstreetmap.org serves nothing past zoom 19
    public var maxTileZoom = 19 {
        didSet {
            precondition(
                (0...deepestTileZoom).contains(maxTileZoom),
                "maxTileZoom is \(maxTileZoom), outside 0 to \(deepestTileZoom)")
            tv_map_set_max_tile_zoom(map, UInt8(maxTileZoom))
            setNeedsDisplay()
        }
    }

    public var tileUrlTemplate = MapView.defaultTileUrlTemplate {
        didSet {
            rasterSource = sourceKey(tileUrlTemplate)
            tv_map_set_tile_url(map, tileUrlTemplate)
            tv_cache_clear(map)
            decoded.removeAll()
            decodedByLastUse.removeAll()
            setNeedsDisplay()
        }
    }

    public var vectorTileUrlTemplate: String? {
        didSet {
            vectorSource = vectorTileUrlTemplate.map(sourceKey)
            tv_map_set_vector_tile_url(map, vectorTileUrlTemplate ?? "")
            tv_vector_cache_clear(map)
            setNeedsDisplay()
        }
    }

    public func setStyle(_ styleJson: String?) throws {
        if let message = takeString(tv_map_set_style(map, styleJson)) {
            throw StyleError(message: message)
        }
        setNeedsDisplay()
    }

    @discardableResult
    public func setLayerStyle(
        layerName: String, fillColor: UIColor, strokeColor: UIColor, strokeWidth: Float = 1.5
    ) -> Bool {
        let isSet = tv_map_set_layer_style(
            map, layerName, argb(fillColor), argb(strokeColor), strokeWidth)
        if isSet { setNeedsDisplay() }
        return isSet
    }

    public var visibleVectorLayers: [String] {
        (0..<tv_map_vector_layer_count(map)).map { takeString(tv_map_vector_layer_name(map, $0))! }
    }

    public var zoom: Double {
        get { tv_map_get_zoom(map) }
        set {
            tv_map_set_zoom(map, clampedZoom(newValue))
            cameraMoved()
        }
    }

    public var bearing: Double {
        get { tv_map_get_bearing(map) }
        set {
            tv_map_set_bearing(map, newValue)
            cameraMoved()
        }
    }

    public var cameraPosition: CameraPosition {
        CameraPosition(
            latitude: tv_map_get_center_lat(map),
            longitude: tv_map_get_center_lon(map),
            zoom: tv_map_get_zoom(map),
            bearing: tv_map_get_bearing(map))
    }

    public var visibleBounds: VisibleBounds? {
        if viewportSize == .zero { return nil }
        var visible = TvBounds()
        tv_map_visible_bounds(map, &visible)
        return VisibleBounds(
            minLatitude: visible.min_lat,
            minLongitude: visible.min_lon,
            maxLatitude: visible.max_lat,
            maxLongitude: visible.max_lon)
    }

    public var onCameraChange: ((CameraPosition) -> Void)?

    public func setCenter(latitude: Double, longitude: Double) {
        tv_map_set_center(map, latitude, longitude)
        cameraMoved()
    }

    private func cameraMoved() {
        setNeedsDisplay()
        onCameraChange?(cameraPosition)
    }

    private func clampedZoom(_ zoom: Double) -> Double {
        min(max(zoom, minZoom), maxZoom)
    }

    private func clampZoomIntoRange() {
        let clamped = clampedZoom(zoom)
        if clamped != zoom { zoom = clamped }
    }

    // MARK: - Offline

    public var diskCacheSizeBytes: Int {
        get { tileStore.maxBytes }
        set { tileStore.maxBytes = newValue }
    }

    public var diskCacheBytes: Int { tileStore.sizeBytes }

    public func estimateRegion(
        minLatitude: Double,
        minLongitude: Double,
        maxLatitude: Double,
        maxLongitude: Double,
        minZoom: Int,
        maxZoom: Int
    ) -> RegionEstimate {
        let sources = vectorTileUrlTemplate == nil ? 1 : 2
        let tileCount = tv_region_tile_count(
            minLatitude, minLongitude, maxLatitude, maxLongitude, UInt8(minZoom), UInt8(maxZoom))
        let estimatedBytes = tv_region_estimated_bytes(
            minLatitude, minLongitude, maxLatitude, maxLongitude, UInt8(minZoom), UInt8(maxZoom))
        return RegionEstimate(
            tileCount: Int(tileCount) * sources, estimatedBytes: Int(estimatedBytes) * sources)
    }

    @discardableResult
    public func downloadRegion(
        name: String,
        minLatitude: Double,
        minLongitude: Double,
        maxLatitude: Double,
        maxLongitude: Double,
        minZoom: Int,
        maxZoom: Int,
        listener: (any RegionDownloadListener)? = nil
    ) throws -> RegionDownload {
        let estimate = estimateRegion(
            minLatitude: minLatitude,
            minLongitude: minLongitude,
            maxLatitude: maxLatitude,
            maxLongitude: maxLongitude,
            minZoom: minZoom,
            maxZoom: maxZoom)
        if estimate.tileCount == 0 { throw RegionError.coversNoTiles(name: name) }
        if estimate.tileCount > maxRegionTiles {
            throw RegionError.tooManyTiles(name: name, tileCount: estimate.tileCount)
        }

        let region = OfflineRegion(
            name: name,
            minLatitude: minLatitude,
            minLongitude: minLongitude,
            maxLatitude: maxLatitude,
            maxLongitude: maxLongitude,
            minZoom: minZoom,
            maxZoom: maxZoom)
        let tiles = regionTiles(region)
        let download = RegionDownload()
        downloads.append(download)
        Task { [weak self, regionStore] in
            await regionStore.download(
                region, tiles: tiles, download: download, listener: listener)
            guard let self else { return }
            downloads.removeAll { $0 === download }
            setNeedsDisplay()
        }
        return download
    }

    public func regions() -> [OfflineRegion] {
        regionStore.regions()
    }

    @discardableResult
    public func deleteRegion(name: String) -> Bool {
        let deleted = regionStore.delete(name: name)
        if deleted { setNeedsDisplay() }
        return deleted
    }

    private func regionTiles(_ region: OfflineRegion) -> [SourceTile] {
        let count = tv_region_plan(
            map,
            region.minLatitude,
            region.minLongitude,
            region.maxLatitude,
            region.maxLongitude,
            UInt8(region.minZoom),
            UInt8(region.maxZoom))
        defer { tv_region_clear(map) }
        return (0..<count).flatMap { index in
            var planned = TvTileCoordinate()
            tv_region_tile_at(map, index, &planned)
            let coordinate = TileCoordinate(z: planned.z, x: planned.x, y: planned.y)
            return [rasterTile(coordinate), vectorTile(coordinate)].compactMap { $0 }
        }
    }

    // MARK: - Location and navigation

    public var trackingMode: TrackingMode {
        get { TrackingMode(code: tv_map_get_tracking_mode(map)) }
        set {
            tv_map_set_tracking_mode(map, newValue.code)
            cameraMoved()
        }
    }

    public func setUserLocation(
        latitude: Double,
        longitude: Double,
        accuracyMetres: Double = -1,
        bearingDegrees: Double = .nan
    ) {
        tv_map_set_user_location(map, latitude, longitude, accuracyMetres, bearingDegrees)
        if trackingMode == .none {
            setNeedsDisplay()
        } else {
            cameraMoved()
        }
    }

    public func startNavigation(_ route: Route) -> Bool {
        let points = route.points.map {
            TvRoutePoint(latitude: $0.latitude, longitude: $0.longitude)
        }
        let instructions = route.steps.map { strdup($0.instruction) }
        defer { instructions.forEach { free($0) } }
        let steps = zip(route.steps, instructions).map { step, instruction in
            TvRouteStep(
                instruction: instruction,
                start_index: UInt32(step.startIndex),
                end_index: UInt32(step.endIndex))
        }
        return tv_nav_set_route(map, points, points.count, steps, steps.count)
    }

    public func updateNavigation(latitude: Double, longitude: Double) -> NavProgress? {
        var progress = TvNavProgress()
        guard tv_nav_update(map, latitude, longitude, &progress) else { return nil }
        return navigationProgress(from: progress)
    }

    public var navigationProgress: NavProgress? {
        var progress = TvNavProgress()
        guard tv_nav_progress(map, &progress) else { return nil }
        return navigationProgress(from: progress)
    }

    public func stopNavigation() {
        tv_nav_clear(map)
    }

    private func navigationProgress(from progress: TvNavProgress) -> NavProgress {
        NavProgress(
            status: NavStatus(code: progress.status),
            stepIndex: Int(progress.step_index),
            stepCount: Int(progress.step_count),
            distanceToNextStepMetres: progress.distance_to_next_step_m,
            distanceRemainingMetres: progress.distance_remaining_m,
            instruction: takeString(tv_nav_instruction(map))!)
    }

    // MARK: - Layout and touches

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        // contentScaleFactor changes to the scale of the window's screen
        setNeedsLayout()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        viewportSize = CGSize(
            width: (bounds.width * contentScaleFactor).rounded(),
            height: (bounds.height * contentScaleFactor).rounded())
        tv_map_set_viewport(
            map, UInt32(viewportSize.width), UInt32(viewportSize.height), Float(contentScaleFactor))
        setNeedsDisplay()
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            activeTouches.append(ActiveTouch(touch: touch, identifier: nextTouchIdentifier))
            nextTouchIdentifier += 1
        }
        sendTouches(TV_TOUCH_BEGIN)
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        sendTouches(TV_TOUCH_MOVE)
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        release(touches, lastPhase: TV_TOUCH_END)
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        release(touches, lastPhase: TV_TOUCH_CANCEL)
    }

    private func release(_ touches: Set<UITouch>, lastPhase: Int32) {
        activeTouches.removeAll { touches.contains($0.touch) }
        // the core pans with the remaining finger only after a new begin
        sendTouches(activeTouches.isEmpty ? lastPhase : TV_TOUCH_BEGIN)
    }

    private func sendTouches(_ phase: Int32) {
        let locations = activeTouches.map { $0.touch.location(in: self) }
        tv_map_touch(
            map,
            phase,
            locations.map { Double($0.x * contentScaleFactor) },
            locations.map { Double($0.y * contentScaleFactor) },
            activeTouches.map(\.identifier),
            activeTouches.count)
        tv_map_set_zoom(map, clampedZoom(zoom))
        cameraMoved()
    }

    // MARK: - Drawing

    public override func draw(_ rect: CGRect) {
        let context = UIGraphicsGetCurrentContext()!
        context.saveGState()
        defer { context.restoreGState() }
        context.scaleBy(x: 1 / contentScaleFactor, y: 1 / contentScaleFactor)

        // the core places everything north up
        context.translateBy(x: viewportSize.width / 2, y: viewportSize.height / 2)
        context.rotate(by: -bearing * .pi / 180)
        context.translateBy(x: -viewportSize.width / 2, y: -viewportSize.height / 2)

        drawTiles(in: context)
        drawVectorFeatures(in: context)
        drawUserLocation(in: context)
    }

    private func drawTiles(in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        // antialiased tile edges show the background between neighbours
        context.setShouldAntialias(false)

        for index in 0..<tv_map_visible_tile_count(map) {
            var placement = TvTilePlacement()
            tv_map_visible_tile_at(map, index, &placement)
            let coordinate = TileCoordinate(z: placement.z, x: placement.x, y: placement.y)
            let left = placement.screen_x.rounded()
            let top = placement.screen_y.rounded()
            let destination = CGRect(
                x: CGFloat(left),
                y: CGFloat(top),
                width: CGFloat((placement.screen_x + placement.size).rounded() - left),
                height: CGFloat((placement.screen_y + placement.size).rounded() - top))

            if let image = heldImage(coordinate) {
                image.draw(in: destination)
            } else {
                requestTile(coordinate)
                drawParentTile(of: coordinate, in: destination)
            }
            requestVectorTile(coordinate)
        }
    }

    private func drawParentTile(of coordinate: TileCoordinate, in destination: CGRect) {
        for levelsUp in parentLevels(of: coordinate) {
            guard let parent = heldImage(coordinate.parent(levelsUp: levelsUp))?.cgImage else {
                continue
            }
            let span = 1 << levelsUp
            let side = parent.width / span
            if side == 0 { return }
            let crop = CGRect(
                x: Int(coordinate.x) % span * side,
                y: Int(coordinate.y) % span * side,
                width: side,
                height: side)
            guard let cropped = parent.cropping(to: crop) else { return }
            UIImage(cgImage: cropped).draw(in: destination)
            return
        }
    }

    private func drawVectorFeatures(in context: CGContext) {
        if vectorTileUrlTemplate == nil { return }
        let featureCount = tv_map_vector_frame(map)

        let coordinateCount = tv_map_vector_coords(map, nil, 0)
        if coordinateCount > vectorCoordinates.count {
            vectorCoordinates = [Float](repeating: 0, count: coordinateCount)
        }
        tv_map_vector_coords(map, &vectorCoordinates, coordinateCount)

        let ringCount = tv_map_vector_rings(map, nil, 0)
        if ringCount > vectorRings.count {
            vectorRings = [UInt32](repeating: 0, count: ringCount)
        }
        tv_map_vector_rings(map, &vectorRings, ringCount)

        context.setLineJoin(.round)
        context.setLineCap(.round)
        for index in 0..<featureCount {
            var feature = TvVectorFeature()
            tv_map_vector_feature_at(map, index, &feature)
            draw(feature, in: context)
        }
    }

    private func vectorPoint(at offset: Int) -> CGPoint {
        CGPoint(
            x: CGFloat(vectorCoordinates[offset]), y: CGFloat(vectorCoordinates[offset + 1]))
    }

    private func draw(_ feature: TvVectorFeature, in context: CGContext) {
        let hasFill = isVisible(argb: feature.fill_argb)
        let hasStroke = isVisible(argb: feature.stroke_argb) && feature.stroke_width > 0
        context.setFillColor(color(argb: feature.fill_argb))
        context.setStrokeColor(color(argb: feature.stroke_argb))
        context.setLineWidth(CGFloat(feature.stroke_width))

        if feature.kind == TV_VECTOR_POINT {
            let circle = circleBounds(
                center: vectorPoint(at: Int(feature.coord_offset)),
                radius: CGFloat(feature.point_radius))
            if hasFill { context.fillEllipse(in: circle) }
            if hasStroke { context.strokeEllipse(in: circle) }
            return
        }

        let isPolygon = feature.kind == TV_VECTOR_POLYGON
        let path = CGMutablePath()
        var ringStart = Int(feature.coord_offset)
        let firstRing = Int(feature.ring_offset)
        for ring in vectorRings[firstRing..<firstRing + Int(feature.ring_count)] {
            let ringEnd = ringStart + Int(ring) * 2
            path.addLines(
                between: stride(from: ringStart, to: ringEnd, by: 2).map(vectorPoint(at:)))
            if isPolygon { path.closeSubpath() }
            ringStart = ringEnd
        }

        if isPolygon && hasFill {
            context.addPath(path)
            context.fillPath(using: .evenOdd)
        }
        if hasStroke {
            context.addPath(path)
            context.strokePath()
        }
    }

    private func drawUserLocation(in context: CGContext) {
        var location = TvUserLocation()
        guard tv_map_user_location(map, &location) else { return }
        var projected = TvScreenPoint()
        tv_map_project(map, location.latitude, location.longitude, &projected)
        let center = CGPoint(x: CGFloat(projected.x), y: CGFloat(projected.y))
        let dotRadius = 7 * contentScaleFactor

        let accuracyRadius = CGFloat(location.accuracy_m / tv_map_metres_per_pixel(map))
        if accuracyRadius > dotRadius {
            context.setFillColor(locationBlue.copy(alpha: 38 / 255)!)
            context.fillEllipse(in: circleBounds(center: center, radius: accuracyRadius))
        }

        if !location.bearing_deg.isNaN {
            context.saveGState()
            context.translateBy(x: center.x, y: center.y)
            context.rotate(by: location.bearing_deg * .pi / 180)
            context.setFillColor(locationBlue)
            context.move(to: CGPoint(x: 0, y: -2.6 * dotRadius))
            context.addLine(to: CGPoint(x: -1.1 * dotRadius, y: -1.1 * dotRadius))
            context.addLine(to: CGPoint(x: 1.1 * dotRadius, y: -1.1 * dotRadius))
            context.fillPath()
            context.restoreGState()
        }

        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fillEllipse(
            in: circleBounds(center: center, radius: dotRadius + 2 * contentScaleFactor))
        context.setFillColor(locationBlue)
        context.fillEllipse(in: circleBounds(center: center, radius: dotRadius))
    }

    private func circleBounds(center: CGPoint, radius: CGFloat) -> CGRect {
        CGRect(
            x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
    }

    // MARK: - Tiles

    private var tileLoader: TileLoader {
        TileLoader(regionStore: regionStore, tileStore: tileStore, fetch: TileFetcher().get)
    }

    private func parentLevels(of coordinate: TileCoordinate) -> Range<Int> {
        1..<min(maxParentLevels, Int(coordinate.z)) + 1
    }

    private func heldImage(_ coordinate: TileCoordinate) -> UIImage? {
        if let image = decoded[coordinate] {
            decodedByLastUse.removeAll { $0 == coordinate }
            decodedByLastUse.append(coordinate)
            return image
        }
        let length = tv_cache_get(map, coordinate.z, coordinate.x, coordinate.y, nil, 0)
        if length == 0 { return nil }
        var body = [UInt8](repeating: 0, count: length)
        tv_cache_get(map, coordinate.z, coordinate.x, coordinate.y, &body, length)
        guard let image = UIImage(data: Data(body)) else { return nil }

        decoded[coordinate] = image
        decodedByLastUse.append(coordinate)
        if decodedByLastUse.count > maxDecodedTiles {
            decoded[decodedByLastUse.removeFirst()] = nil
        }
        return image
    }

    private func requestTile(_ coordinate: TileCoordinate) {
        let request = TileRequest(source: rasterSource, coordinate: coordinate)
        guard inFlight.insert(request).inserted else { return }

        let candidates = tileAndMissingParents(coordinate)
        Task { [weak self, tileLoader] in
            let loaded = await tileLoader.loadFirstAvailable(candidates)
            guard let self else { return }
            inFlight.remove(request)
            guard let loaded, loaded.tile.source == rasterSource else { return }
            let tile = loaded.tile.coordinate
            loaded.body.withUnsafeBytes {
                _ = tv_cache_put(
                    map, tile.z, tile.x, tile.y,
                    $0.bindMemory(to: UInt8.self).baseAddress, $0.count, nil)
            }
            setNeedsDisplay()
        }
    }

    private func tileAndMissingParents(_ coordinate: TileCoordinate) -> [SourceTile] {
        let missingParents = parentLevels(of: coordinate).lazy
            .map { coordinate.parent(levelsUp: $0) }
            .prefix { self.heldImage($0) == nil }
        return ([coordinate] + missingParents).compactMap(rasterTile)
    }

    private func requestVectorTile(_ coordinate: TileCoordinate) {
        guard !tv_vector_cache_has(map, coordinate.z, coordinate.x, coordinate.y),
            let tile = vectorTile(coordinate)
        else { return }
        let request = TileRequest(source: tile.source, coordinate: coordinate)
        guard vectorInFlight.insert(request).inserted else { return }

        Task { [weak self, tileLoader] in
            let loaded = await tileLoader.loadFirstAvailable([tile])
            guard let self else { return }
            vectorInFlight.remove(request)
            guard let loaded, loaded.tile.source == vectorSource else { return }
            loaded.body.withUnsafeBytes {
                _ = tv_vector_cache_put(
                    map, coordinate.z, coordinate.x, coordinate.y,
                    $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
            }
            setNeedsDisplay()
        }
    }

    private func rasterTile(_ coordinate: TileCoordinate) -> SourceTile? {
        guard
            let url = takeString(
                tv_map_tile_url(map, coordinate.z, coordinate.x, coordinate.y)),
            !url.isEmpty
        else { return nil }
        return SourceTile(
            source: rasterSource, coordinate: coordinate, url: url, isReadable: isImage)
    }

    private func vectorTile(_ coordinate: TileCoordinate) -> SourceTile? {
        guard let vectorSource,
            let url = takeString(
                tv_map_vector_tile_url(map, coordinate.z, coordinate.x, coordinate.y)),
            !url.isEmpty
        else { return nil }
        return SourceTile(
            source: vectorSource, coordinate: coordinate, url: url, isReadable: isVectorTile)
    }
}
