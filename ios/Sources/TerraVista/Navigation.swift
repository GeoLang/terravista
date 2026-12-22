import TerraVistaFFI

public func distanceBetween(
    latitude1: Double, longitude1: Double, latitude2: Double, longitude2: Double
) -> Double {
    tv_distance_between(latitude1, longitude1, latitude2, longitude2)
}

public func bearingBetween(
    latitude1: Double, longitude1: Double, latitude2: Double, longitude2: Double
) -> Double {
    tv_bearing_between(latitude1, longitude1, latitude2, longitude2)
}

public enum TrackingMode: Sendable {
    case none
    case follow
    case followWithHeading
    case followWithCourse

    init(code: Int32) {
        switch code {
        case TV_TRACKING_NONE: self = .none
        case TV_TRACKING_FOLLOW: self = .follow
        case TV_TRACKING_FOLLOW_WITH_HEADING: self = .followWithHeading
        case TV_TRACKING_FOLLOW_WITH_COURSE: self = .followWithCourse
        default: preconditionFailure("unknown tracking mode \(code)")
        }
    }

    var code: Int32 {
        switch self {
        case .none: TV_TRACKING_NONE
        case .follow: TV_TRACKING_FOLLOW
        case .followWithHeading: TV_TRACKING_FOLLOW_WITH_HEADING
        case .followWithCourse: TV_TRACKING_FOLLOW_WITH_COURSE
        }
    }
}

public struct RoutePoint: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public struct RouteStep: Equatable, Sendable {
    public let instruction: String
    public let startIndex: Int
    public let endIndex: Int

    public init(instruction: String, startIndex: Int, endIndex: Int) {
        self.instruction = instruction
        self.startIndex = startIndex
        self.endIndex = endIndex
    }
}

public struct Route: Equatable, Sendable {
    public let points: [RoutePoint]
    public let steps: [RouteStep]

    public init(points: [RoutePoint], steps: [RouteStep]) {
        self.points = points
        self.steps = steps
    }
}

public enum NavStatus: Sendable {
    case onRoute
    case offRoute
    case arrived

    init(code: Int32) {
        switch code {
        case TV_NAV_ON_ROUTE: self = .onRoute
        case TV_NAV_OFF_ROUTE: self = .offRoute
        case TV_NAV_ARRIVED: self = .arrived
        default: preconditionFailure("unknown navigation status \(code)")
        }
    }
}

public struct NavProgress: Equatable, Sendable {
    public let status: NavStatus
    public let stepIndex: Int
    public let stepCount: Int
    public let distanceToNextStepMetres: Double
    public let distanceRemainingMetres: Double
    public let instruction: String
}
