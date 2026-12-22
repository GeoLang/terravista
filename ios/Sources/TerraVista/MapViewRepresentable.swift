import SwiftUI

public struct MapViewRepresentable: UIViewRepresentable {
    @Binding private var camera: CameraPosition
    private let minZoom: Double
    private let maxZoom: Double
    private let maxTileZoom: Int
    private let tileUrlTemplate: String
    private let vectorTileUrlTemplate: String?

    public init(
        camera: Binding<CameraPosition>,
        minZoom: Double = 0,
        maxZoom: Double = 18,
        maxTileZoom: Int = 19,
        tileUrlTemplate: String = MapView.defaultTileUrlTemplate,
        vectorTileUrlTemplate: String? = nil
    ) {
        _camera = camera
        self.minZoom = minZoom
        self.maxZoom = maxZoom
        self.maxTileZoom = maxTileZoom
        self.tileUrlTemplate = tileUrlTemplate
        self.vectorTileUrlTemplate = vectorTileUrlTemplate
    }

    public func makeUIView(context: Context) -> MapView {
        MapView(frame: .zero)
    }

    public func updateUIView(_ map: MapView, context: Context) {
        apply(to: map)
    }

    func apply(to map: MapView) {
        // SwiftUI rejects a state change made during a view update
        map.onCameraChange = nil

        if map.minZoom != minZoom { map.minZoom = minZoom }
        if map.maxZoom != maxZoom { map.maxZoom = maxZoom }
        if map.maxTileZoom != maxTileZoom { map.maxTileZoom = maxTileZoom }
        if map.tileUrlTemplate != tileUrlTemplate { map.tileUrlTemplate = tileUrlTemplate }
        if map.vectorTileUrlTemplate != vectorTileUrlTemplate {
            map.vectorTileUrlTemplate = vectorTileUrlTemplate
        }

        let current = map.cameraPosition
        if (camera.latitude, camera.longitude) != (current.latitude, current.longitude) {
            map.setCenter(latitude: camera.latitude, longitude: camera.longitude)
        }
        if camera.zoom != current.zoom { map.zoom = camera.zoom }
        if camera.bearing != current.bearing { map.bearing = camera.bearing }

        map.onCameraChange = { camera = $0 }
        if map.cameraPosition != camera {
            Task { camera = map.cameraPosition }
        }
    }
}
