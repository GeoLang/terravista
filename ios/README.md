# TerraVista for iOS

A Swift package with a map view for iOS 16 and later. The Rust core comes
prebuilt in an XCFramework, so an app needs no Rust toolchain.

## Install

```swift
.package(url: "https://github.com/GeoLang/terravista", from: "0.5.0")
```

## UIKit

```swift
import TerraVista

let map = MapView(frame: view.bounds)
map.setCenter(latitude: 51.5074, longitude: -0.1278)
map.zoom = 12
map.onCameraChange = { print($0) }
view.addSubview(map)
```

Use `MapView` from the main actor. The native map is freed with the view.

| Member | Meaning |
|--------|---------|
| `setCenter(latitude:longitude:)` | move the centre |
| `cameraPosition` | current centre, zoom and bearing |
| `zoom` | camera zoom, clamped to `minZoom`...`maxZoom` |
| `bearing` | rotation in degrees, 0 is north up |
| `minZoom` / `maxZoom` | zoom limits, default 0 and 18 |
| `tileUrlTemplate` | XYZ template, default OpenStreetMap |
| `maxTileZoom` | deepest zoom the tile source serves, default 19 |
| `vectorTileUrlTemplate` | XYZ template for MVT tiles, nil for none |
| `setStyle(_:)` | draw the vector tiles with a Mapbox GL style document, nil for the built-in look. Throws `StyleError` with the layer that cannot be drawn. See the [reference](../docs/reference.md#style-documents) |
| `setLayerStyle(layerName:fillColor:strokeColor:strokeWidth:)` | how one vector layer draws in the built-in look, the width in device pixels. False while a style document is set |
| `visibleVectorLayers` | layer names in the last drawn vector frame |
| `visibleBounds` | the box the map is showing, nil before layout |
| `diskCacheSizeBytes` / `diskCacheBytes` | tile cache cap, default 512 MB, and current size |
| `estimateRegion(...)` | tiles and bytes a region needs |
| `downloadRegion(name:...:listener:)` | save a region to disk |
| `regions()` / `deleteRegion(name:)` | list and delete saved regions |
| `onCameraChange` | called on every camera move |
| `setUserLocation(latitude:longitude:accuracyMetres:bearingDegrees:)` | draw the position dot and move a tracking camera |
| `trackingMode` | `.none`, `.follow`, `.followWithHeading` or `.followWithCourse` |
| `startNavigation(_:)` / `stopNavigation()` | follow a route, or drop it |
| `updateNavigation(latitude:longitude:)` / `navigationProgress` | progress for a fix, or for the last one |

## SwiftUI

```swift
struct ContentView: View {
    @State private var camera = CameraPosition(latitude: 51.5074, longitude: -0.1278, zoom: 12)

    var body: some View {
        MapViewRepresentable(camera: $camera, maxZoom: 17)
    }
}
```

The binding moves the map, and gestures update the binding. For regions,
location and navigation, wrap a `MapView` you hold in a `UIViewRepresentable`,
as `Sample/TerraVistaSample/ContentView.swift` does.

Swift 6.2.4 (Xcode 26.3) crashes when it compiles `Binding(get:set:)` with
`@MainActor` closures. Pass a binding to a `@State` or `@Published` property.

## Offline

Fetched tiles are saved under `Caches/terravista-tiles`, which iOS may delete.
Regions are saved under `Application Support/terravista-regions`, which iOS
does not delete and iCloud does not back up.

```swift
guard let bounds = map.visibleBounds else { return }
let zoom = Int(map.zoom)
let download = try map.downloadRegion(
    name: "home",
    minLatitude: bounds.minLatitude, minLongitude: bounds.minLongitude,
    maxLatitude: bounds.maxLatitude, maxLongitude: bounds.maxLongitude,
    minZoom: zoom, maxZoom: zoom + 2,
    listener: self)
```

`downloadRegion` throws `RegionError` for a region with no tiles or more than
`maxRegionTiles`, 10,000. Public tile servers, OpenStreetMap included,
[forbid bulk downloading](https://operations.osmfoundation.org/policies/tiles/),
so check `estimateRegion` first. The listener's `onFinished` gets nil when the
download was cancelled or could not be saved.

## Location

The library does not read CoreLocation. The app asks for the permission and
passes each fix to `setUserLocation`. Pass a negative accuracy or a NaN bearing
when unknown. `CLLocation.course` is negative when unknown, so convert it.

## Build from source

Needs a Mac with Xcode 26 and rustup.

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios
ios/build-xcframework.sh
export TERRAVISTA_LOCAL_FFI=1
xcodebuild test -scheme TerraVista -destination 'platform=iOS Simulator,name=iPhone 17'
open ios/Sample/TerraVistaSample.xcodeproj
```

`TERRAVISTA_LOCAL_FFI` makes `Package.swift` use the XCFramework in `ios/build`.
Xcode has to be started from the shell that sets it, so quit a running Xcode
first.

## Release

Run the `iOS release` workflow with the new version. It bumps the version,
rebuilds the Android libraries, tags the commit and publishes the XCFramework.
