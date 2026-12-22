import SwiftUI
import TerraVista
import os

struct Basemap: Hashable {
    let name: String
    let tileUrlTemplate: String
}

let basemaps = [
    Basemap(name: "OSM", tileUrlTemplate: MapView.defaultTileUrlTemplate),
    Basemap(
        name: "Satellite",
        tileUrlTemplate:
            "https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}"
    ),
    Basemap(name: "Topo", tileUrlTemplate: "https://tile.opentopomap.org/{z}/{x}/{y}.png"),
    Basemap(
        name: "Voyager",
        tileUrlTemplate: "https://basemaps.cartocdn.com/rastertiles/voyager/{z}/{x}/{y}.png"),
    Basemap(
        name: "Light", tileUrlTemplate: "https://basemaps.cartocdn.com/light_all/{z}/{x}/{y}.png"),
    Basemap(
        name: "Dark", tileUrlTemplate: "https://basemaps.cartocdn.com/dark_all/{z}/{x}/{y}.png"),
]

// openfreemap changes its tile url, and the current one is in this document
private let openFreeMapTileJson = URL(string: "https://tiles.openfreemap.org/planet")!

private let fallbackVectorSource = VectorSource(
    name: "MapLibre demo",
    tileUrlTemplate: "https://demotiles.maplibre.org/tiles/{z}/{x}/{y}.pbf",
    tilesetMaxZoom: 6,
    attribution: "MapLibre demo tiles, country polygons from Natural Earth")

private let london = CameraPosition(latitude: 51.5074, longitude: -0.1278, zoom: 12)
private let rasterMaxZoom = 17.0
private let regionName = "current view"

private let demoRoute = Route(
    points: [
        RoutePoint(latitude: 51.5074, longitude: -0.1278),
        RoutePoint(latitude: 51.5035, longitude: -0.1258),
        RoutePoint(latitude: 51.5008, longitude: -0.1246),
        RoutePoint(latitude: 51.5010, longitude: -0.1220),
    ],
    steps: [
        RouteStep(instruction: "Head south on Whitehall", startIndex: 0, endIndex: 1),
        RouteStep(instruction: "Continue to Westminster Bridge", startIndex: 1, endIndex: 2),
        RouteStep(instruction: "Cross the bridge", startIndex: 2, endIndex: 3),
    ])

private func simulatedFixes(along route: Route) -> [RoutePoint] {
    let fixesPerLeg = 20
    let legs = zip(route.points, route.points.dropFirst())
    let fixes = legs.flatMap { start, end in
        (0..<fixesPerLeg).map { index in
            let fraction = Double(index) / Double(fixesPerLeg)
            return RoutePoint(
                latitude: start.latitude + (end.latitude - start.latitude) * fraction,
                longitude: start.longitude + (end.longitude - start.longitude) * fraction)
        }
    }
    return fixes + route.points.suffix(1)
}

private func megabytes(_ bytes: Int) -> String {
    String(format: "%.1f MB", Double(bytes) / 1024 / 1024)
}

struct RegionOffer {
    let bounds: VisibleBounds
    let zooms: ClosedRange<Int>
    let estimate: RegionEstimate

    var isTooLarge: Bool { estimate.tileCount > maxRegionTiles }

    var summary: String {
        isTooLarge
            ? "\(estimate.tileCount) tiles, over the \(maxRegionTiles) limit. Zoom in and try again."
            : "zoom \(zooms.lowerBound) to \(zooms.upperBound)\n"
                + "\(estimate.tileCount) tiles, about \(megabytes(estimate.estimatedBytes))"
    }
}

@MainActor
final class SampleModel: ObservableObject, RegionDownloadListener {
    let map = MapView(frame: .zero)

    @Published private(set) var readout = ""
    @Published private(set) var bearing = 0.0
    @Published private(set) var isVectorOn = false
    @Published private(set) var isWalking = false
    @Published private(set) var isLocating = false
    @Published private(set) var download: RegionDownload?
    @Published private(set) var hasSavedRegion = false
    @Published private(set) var regionOffer: RegionOffer?
    @Published var isOfferingRegion = false
    @Published var basemap = basemaps[0] {
        didSet {
            map.tileUrlTemplate = basemap.tileUrlTemplate
            showCamera()
        }
    }

    private let logger = Logger(
        subsystem: "dev.geolang.terravista.sample", category: "TerraVistaSample")
    private var vectorSource: VectorSource?
    private var vectorTask: Task<Void, Never>?
    private var walk: Task<Void, Never>?
    private var locationFeed: LocationFeed?

    init() {
        map.maxZoom = rasterMaxZoom
        map.zoom = london.zoom
        map.onCameraChange = { [weak self] camera in
            self?.bearing = camera.bearing
            if self?.isWalking == false { self?.showCamera() }
        }
        map.setCenter(latitude: london.latitude, longitude: london.longitude)
        showSavedRegion()
    }

    private func showCamera() {
        let camera = map.cameraPosition
        let line = String(
            format: "%@  zoom %.2f  bearing %.1f  %.5f, %.5f",
            basemap.name, camera.zoom, camera.bearing, camera.latitude, camera.longitude)
        readout = isVectorOn ? "\(line)\n\(vectorLine)" : line
    }

    func zoom(by steps: Double) {
        map.zoom += steps
    }

    func faceNorth() {
        map.bearing = 0
    }

    // MARK: - Vector source

    private var vectorLine: String {
        guard let vectorSource else { return "vector source: loading" }
        let layers = map.visibleVectorLayers
        return "\(vectorSource.name) to z\(vectorSource.tilesetMaxZoom)  \(vectorSource.attribution)\n"
            + "vector layers: \(layers.isEmpty ? "waiting" : layers.joined(separator: ", "))"
    }

    func toggleVectorLayer() {
        if isVectorOn {
            hideVectorLayer()
        } else {
            isVectorOn = true
            showCamera()
            vectorTask = Task { await showVectorLayer() }
        }
    }

    private func showVectorLayer() async {
        let source: VectorSource
        if let vectorSource {
            source = vectorSource
        } else {
            source = await loadVectorSource()
        }
        if Task.isCancelled { return }
        vectorSource = source
        if source == fallbackVectorSource { styleFallbackLayers() }
        map.vectorTileUrlTemplate = source.tileUrlTemplate
        // a 3x screen draws tiles two zooms deeper than the camera
        map.maxZoom = Double(source.tilesetMaxZoom - 2)
        map.zoom = london.zoom

        while map.visibleVectorLayers.isEmpty && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        if !Task.isCancelled { showCamera() }
    }

    private func loadVectorSource() async -> VectorSource {
        do {
            let source = try await fetchVectorSource(from: openFreeMapTileJson)
            return VectorSource(
                name: source.name, tileUrlTemplate: source.tileUrlTemplate,
                tilesetMaxZoom: source.tilesetMaxZoom,
                attribution: try plainText(source.attribution))
        } catch {
            logger.error("vector source failed: \(error)")
            return fallbackVectorSource
        }
    }

    private func plainText(_ html: String) throws -> String {
        try NSAttributedString(
            data: Data(html.utf8),
            options: [
                .documentType: NSAttributedString.DocumentType.html,
                .characterEncoding: String.Encoding.utf8.rawValue,
            ],
            documentAttributes: nil
        ).string.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func styleFallbackLayers() {
        map.setLayerStyle(
            layerName: "countries",
            fillColor: UIColor(red: 0.30, green: 0.69, blue: 0.31, alpha: 0.43),
            strokeColor: UIColor(red: 0.11, green: 0.37, blue: 0.13, alpha: 1),
            strokeWidth: 2)
        map.setLayerStyle(
            layerName: "geolines",
            fillColor: .clear,
            strokeColor: UIColor(red: 0.13, green: 0.13, blue: 0.13, alpha: 0.55),
            strokeWidth: 1)
    }

    private func hideVectorLayer() {
        vectorTask?.cancel()
        isVectorOn = false
        map.vectorTileUrlTemplate = nil
        map.maxZoom = rasterMaxZoom
        map.zoom = london.zoom
        map.setCenter(latitude: london.latitude, longitude: london.longitude)
    }

    // MARK: - Offline region

    func regionButtonTapped() {
        if let download {
            download.cancel()
        } else if hasSavedRegion {
            map.deleteRegion(name: regionName)
            showSavedRegion()
            readout = "region deleted"
        } else {
            offerRegion()
        }
    }

    private func offerRegion() {
        guard let bounds = map.visibleBounds else { return }
        let minZoom = Int(map.zoom)
        let maxZoom = minZoom + 2
        regionOffer = RegionOffer(
            bounds: bounds,
            zooms: minZoom...maxZoom,
            estimate: map.estimateRegion(
                minLatitude: bounds.minLatitude, minLongitude: bounds.minLongitude,
                maxLatitude: bounds.maxLatitude, maxLongitude: bounds.maxLongitude,
                minZoom: minZoom, maxZoom: maxZoom))
        isOfferingRegion = true
    }

    func startDownload(_ offer: RegionOffer) {
        do {
            download = try map.downloadRegion(
                name: regionName,
                minLatitude: offer.bounds.minLatitude, minLongitude: offer.bounds.minLongitude,
                maxLatitude: offer.bounds.maxLatitude, maxLongitude: offer.bounds.maxLongitude,
                minZoom: offer.zooms.lowerBound, maxZoom: offer.zooms.upperBound,
                listener: self)
        } catch {
            readout = error.localizedDescription
        }
    }

    func onProgress(completed: Int, failed: Int, total: Int) {
        readout = "region: \(completed)/\(total) tiles, \(failed) failed"
    }

    func onFinished(region: OfflineRegion?) {
        download = nil
        showSavedRegion()
        if region == nil { readout = "region cancelled" }
    }

    private func showSavedRegion() {
        let saved = map.regions().first { $0.name == regionName }
        hasSavedRegion = saved != nil
        if let saved {
            readout =
                "region: \(saved.tileCount) tiles, \(megabytes(saved.sizeBytes)), "
                + "cache \(megabytes(map.diskCacheBytes))"
        }
    }

    // MARK: - Simulated walk

    func toggleWalk() {
        if isWalking {
            stopWalk()
        } else {
            startWalk()
        }
    }

    private func startWalk() {
        guard map.startNavigation(demoRoute) else { return }
        // the walk is at zoom 16, past the last zoom of the vector sources
        if isVectorOn { hideVectorLayer() }
        if isLocating { stopLocating() }
        isWalking = true
        map.zoom = 16
        map.trackingMode = .followWithCourse
        walk = Task {
            let fixes = simulatedFixes(along: demoRoute)
            for (index, fix) in fixes.enumerated() {
                step(to: fix, next: index + 1 < fixes.count ? fixes[index + 1] : nil)
                try? await Task.sleep(nanoseconds: 400_000_000)
                if Task.isCancelled { return }
            }
            stopWalk()
        }
    }

    private func step(to fix: RoutePoint, next: RoutePoint?) {
        let course = next.map {
            bearingBetween(
                latitude1: fix.latitude, longitude1: fix.longitude,
                latitude2: $0.latitude, longitude2: $0.longitude)
        }
        map.setUserLocation(
            latitude: fix.latitude, longitude: fix.longitude, accuracyMetres: 12,
            bearingDegrees: course ?? .nan)
        guard let progress = map.updateNavigation(latitude: fix.latitude, longitude: fix.longitude)
        else { return }
        readout = String(
            format: "%@  next %.0f m  left %.0f m  %@",
            progress.instruction, progress.distanceToNextStepMetres,
            progress.distanceRemainingMetres, "\(progress.status)")
    }

    private func stopWalk() {
        walk?.cancel()
        isWalking = false
        map.stopNavigation()
        map.trackingMode = .none
        map.bearing = 0
    }

    // MARK: - Device location

    func toggleLocation() {
        if isLocating {
            stopLocating()
            return
        }
        if isWalking { stopWalk() }
        isLocating = true
        map.trackingMode = .follow
        locationFeed = LocationFeed(
            onFix: { [map] fix in
                map.setUserLocation(
                    latitude: fix.coordinate.latitude,
                    longitude: fix.coordinate.longitude,
                    accuracyMetres: fix.horizontalAccuracy,
                    // CoreLocation reports an unknown course as a negative one
                    bearingDegrees: fix.course < 0 ? .nan : fix.course)
            },
            onError: { [weak self] error in
                self?.stopLocating()
                self?.readout = "location failed: \(error.localizedDescription)"
            })
    }

    private func stopLocating() {
        locationFeed?.stop()
        locationFeed = nil
        isLocating = false
        map.trackingMode = .none
    }
}
