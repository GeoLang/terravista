public struct CameraPosition: Equatable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var zoom: Double
    public var bearing: Double

    public init(latitude: Double, longitude: Double, zoom: Double, bearing: Double = 0) {
        self.latitude = latitude
        self.longitude = longitude
        self.zoom = zoom
        self.bearing = bearing
    }
}

public struct VisibleBounds: Equatable, Sendable {
    public let minLatitude: Double
    public let minLongitude: Double
    public let maxLatitude: Double
    public let maxLongitude: Double
}
