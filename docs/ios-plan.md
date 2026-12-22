# iOS SDK

A checked box is built and in `docs/reference.md`, an unchecked one is not. The
plan adds an iOS SDK beside the Android one: a UIKit `MapView` that draws
what `terravista-ffi` returns with Core Graphics, a SwiftUI wrapper, and
the offline, location and navigation API of the Kotlin library under the
same type and method names. It is shipped as a Swift package whose
binary target is an XCFramework zip attached to each GitHub release. The
Rust core is unchanged. The FFI crate gains a generated C header.

## Machines

GitHub's macOS runners build and test everything, and their artifacts
are the ones released.

A 2026 Apple silicon MacBook, available later, is the machine for local
work: building the XCFramework and the package, running XCTest, and
running the sample app in a current simulator and on a device. It needs
the newest Xcode its macOS takes (Xcode 27 needs macOS Tahoe 26.6), one
iOS simulator runtime, rustup with the three iOS targets below, and
`cbindgen`. A developer forum report puts the iOS 26.2 runtime at about
8 GB. Xcode's own size is not measured here.

Device runs from that MacBook are signed with a free personal team. Its
provisioning profiles expire after seven days, after which the app no
longer launches on the device until Xcode rebuilds and re-signs it.
Nothing signed this way is distributed. Signing for distribution is
out of scope.

The MacBook Air 7,2 (Intel i5, 8 GB, macOS Monterey 12.7.5, Xcode 14.2,
iOS 16.2 simulator runtime, 4.6 GB free) builds nothing. Xcode 14.2 is
the newest Xcode Monterey runs, and the disk has no room for a Rust
toolchain. It runs the sample app that CI builds for the x86_64
simulator, which checks the iOS 16 deployment target on a real iOS 16
runtime. That needs nothing installed beyond what is there, and only
the disk space of the artifact, whose size CI step 9 prints.

```sh
unzip TerraVistaSample-x86_64-simulator.zip
xcrun simctl list devices available       # pick an iOS 16.2 device
xcrun simctl boot <device-udid>
open -a Simulator
xcrun simctl install booted TerraVistaSample.app
xcrun simctl launch booted dev.geolang.terravista.sample
```

The package's minimum is iOS 16.0. Apple documents the deployment
target as the range of OS versions an app supports, and Xcode 26.6
deploys to iOS 15 through 26.5, so an app built by CI with Xcode 26 and
a deployment target of 16.0 runs in the iOS 16.2 simulator. CI checks
the built binary's `minos` and architecture, and the laptop run is the
check that it launches.

## Calling the C FFI from Swift

`crates/terravista-ffi/src/lib.rs` exports a flat C ABI that Swift calls
as it stands, once a header and a module map exist. No exported function
changes for iOS.

Header. The crate ships no header. `android/.../jni/terravista_jni.c`
declares every prototype and struct by hand, and they are updated by
hand to match the Rust. `cbindgen` 0.29.4 (June 2026) generates
`crates/terravista-ffi/include/terravista.h` from
`crates/terravista-ffi/cbindgen.toml` with `language = "C"`. cbindgen
has parsed `#[unsafe(no_mangle)]` since 0.28.0. The header is committed,
and CI regenerates it and fails on a diff. `terravista_jni.c` then
includes it and drops its own typedefs and prototypes, so the two
platforms share one declaration. UniFFI generates Swift directly but
needs the Rust side rewritten around its macros. A hand-written header
drifts from the Rust as the JNI declarations can now.

What the header gives Swift:

- `TvMapState` is opaque, emitted as `typedef struct TvMapState
  TvMapState`, and imported as `OpaquePointer`. `MapView` stores one from
  `tv_map_create` and passes it to `tv_map_destroy` in `deinit`. With no
  `destroy()` the pointer is never null, so the Kotlin `handle == 0L`
  checks have no Swift counterpart.
- The `#[repr(C)]` structs (`TvTilePlacement`, `TvBounds`,
  `TvVectorFeature`, `TvScreenPoint`, `TvUserLocation`, `TvNavProgress`,
  `TvRoutePoint`, `TvRouteStep`, `TvTileCoordinate`) import as Swift
  structs with a zero initializer. Swift passes `&out` for the `out`
  parameters, so the Kotlin scratch arrays (`zxy`, `xys`, `locationOut`,
  `navCounts`) go away.
- The `TV_TOUCH_*`, `TV_GESTURE_*`, `TV_VECTOR_*`, `TV_TRACKING_*` and
  `TV_NAV_*` constants import as `Int32` from `#define`s. The copies in
  `TerraVistaNative.kt` have no Swift counterpart.
- Strings in (`tv_map_set_tile_url`, `tv_map_set_layer_style`) go through
  `withCString`, and Rust copies them before returning.
- Strings out (`tv_map_tile_url`, `tv_map_vector_tile_url`,
  `tv_map_vector_layer_name`, `tv_nav_instruction`, `tv_version`) are
  owned by the caller. One Swift function, `takeString`, copies with
  `String(cString:)` and calls `tv_string_free`, as `take_string` does in
  the JNI glue.
- Byte and float buffers out (`tv_cache_get`, `tv_map_vector_coords`,
  `tv_map_vector_rings`) copy into a caller buffer of `cap` elements and
  return the full length. Swift probes with `cap` 0 for `tv_cache_get`,
  as the JNI glue does, and reuses `[Float]` and `[UInt32]` arrays grown
  to fit for the vector frame, as `MapView.kt` does.
- Arrays in (`tv_map_touch`, `tv_nav_set_route`) use
  `withUnsafeBufferPointer`. Each `TvRouteStep.instruction` must stay
  valid for the call, so `startNavigation` copies the instructions with
  `strdup` and frees them after `tv_nav_set_route` returns.
- No exported function takes a callback, so nothing crosses from Rust
  into Swift.
- `tv_map_set_max_tile_zoom` takes a `uint8_t`, set from the Swift
  `maxTileZoom` property as Kotlin sets it from its own.

Threading. `TvMapState` has no lock. `MapView.kt` guards every call with
`synchronized(sdk)` because fetch threads call `cachePut`. The Swift
`MapView` is `@MainActor` and every `tv_` call runs on the main actor.
Fetches run in tasks and hop back to the main actor to store bytes, so
Swift has no lock.

## Rust targets and the XCFramework

`ios/build-xcframework.sh` builds the `staticlib` that
`terravista-ffi/Cargo.toml` already declares, for three tier 2 targets,
with `IPHONEOS_DEPLOYMENT_TARGET=16.0`:

- `aarch64-apple-ios` for devices
- `aarch64-apple-ios-sim` for the simulator on Apple silicon
- `x86_64-apple-ios` for the simulator on Intel, which the MacBook Air
  needs

`lipo -create` joins the two simulator libraries into one universal
`libterravista_ffi.a`. Apple requires one library per platform, with the
simulator one universal and the device one separate, and forbids a lipo
across device and simulator. The script copies `terravista.h` and
`ios/include/module.modulemap`, which names the module `TerraVistaFFI`,
into `ios/build/include/`. Then:

```sh
xcodebuild -create-xcframework \
    -library target/aarch64-apple-ios/release/libterravista_ffi.a -headers ios/build/include \
    -library ios/build/simulator/libterravista_ffi.a -headers ios/build/include \
    -output ios/build/TerraVistaFFI.xcframework
```

`.dylib` files are not an option, as iOS links dynamic code only from
`.framework` bundles.

## Swift files

Each Kotlin file under `android/terravista/src/main/kotlin/dev/geolang/terravista/`
has a Swift file of the same name under `ios/Sources/TerraVista/`, except
the binding.

| Kotlin | Swift | Contents |
|---|---|---|
| `MapView.kt` | `MapView.swift` | The view. Camera properties, offline, location and navigation API, touch input, drawing, tile requests |
| `TerraVistaNative.kt` and `jni/terravista_jni.c` | none | Swift imports `TerraVistaFFI` and calls `tv_` functions directly. `takeString` is defined in `MapView.swift` |
| `CameraPosition.kt` | `CameraPosition.swift` | `CameraPosition`, `VisibleBounds` structs. `OnCameraChangeListener` becomes the closure property `onCameraChange` |
| `Navigation.kt` | `Navigation.swift` | `distanceBetween`, `bearingBetween`, `TrackingMode`, `RoutePoint`, `RouteStep`, `Route`, `NavStatus`, `NavProgress` |
| `TileFetcher.kt` | `TileFetcher.swift` | One HTTP GET with the `TerraVista/<version>` user agent |
| `TileLoader.kt` | `TileLoader.swift` | `SourceTile`, `LoadedTile`, `TileLoader.loadFirstAvailable` and `fetchReadable`: region, then ambient cache, then network, with bodies that are not tiles discarded |
| `TileStore.kt` | `TileStore.swift` | The ambient disk cache with least-recently-read eviction |
| `RegionStore.kt` | `RegionStore.swift` | `OfflineRegion`, `RegionEstimate`, `RegionDownload`, `RegionDownloadListener`, `maxRegionTiles`, downloads of `SourceTile` lists and `region.json` |
| `res/values/attrs.xml` | none | The `tv*` XML attributes, `tvMaxTileZoom` included, become `MapView` properties and `MapViewRepresentable` parameters |
| none | `MapViewRepresentable.swift` | The SwiftUI `UIViewRepresentable` |

Names follow Swift conventions: `TrackingMode.followWithCourse` for
`FOLLOW_WITH_COURSE`, `setCenter(latitude:longitude:)`,
`downloadRegion(name:minLatitude:...:listener:)`, which throws
`RegionError` where Kotlin's `require` throws `IllegalArgumentException`.
`setLayerStyle` takes `UIColor` where Kotlin takes an Android colour
int, and converts to `0xAARRGGBB`. `maxTileZoom` defaults to 19, the
deepest zoom tile.openstreetmap.org serves, and a value outside 0 to 22
traps, as Kotlin's `require` throws. `TrackingMode` and `NavStatus` are
enums with a `switch` over the `TV_` constants, because Swift takes only
literals as raw values. An unknown code traps, where `NavStatus.fromCode` falls back to `ON_ROUTE`.

`MapViewRepresentable` takes a center, zoom, bearing, deepest tile
zoom, tile template and vector template, creates one `MapView` in `makeUIView`, and sets changed
values in `updateUIView`. It reports camera moves through a binding fed
by `onCameraChange`.

## Platform parts

Drawing. `MapView.kt` `onDraw` is three passes: raster tiles from
`tv_map_visible_tile_count` and `tv_map_visible_tile_at`, vector
features from `tv_map_vector_frame`, then the location dot from
`tv_map_user_location` and `tv_map_project`. It does not use
`FrameBuilder` from `renderer.rs`, and neither does Swift. `draw(_:)`
gets the `CGContext` from `UIGraphicsGetCurrentContext` and does the
same passes:

- `canvas.rotate(-bearing, w/2, h/2)` becomes `translateBy`,
  `rotate(by:)` in radians and `translateBy` back. Both rotate clockwise
  for a positive angle in a y-down space, so the sign carries over.
- The core returns device pixels. `draw(_:)` works in points, so it
  scales the context by `1 / contentScaleFactor` once and draws in
  pixels after that. `layoutSubviews` calls `tv_map_set_viewport` with
  the bounds in pixels and `contentScaleFactor` as the pixel ratio, as
  `onSizeChanged` does with `density`.
- `BitmapFactory.decodeByteArray` becomes `UIImage(data:)`, kept in a
  128-entry dictionary with an access-ordered key list, as `decoded` is.
  `heldBitmap` decodes from the core's cache with `tv_cache_get` on a
  miss, for a tile and for its parents alike.
  Tiles draw with `UIImage.draw(in:)`, which corrects for UIKit's
  flipped context where `CGContext.draw` draws upside down.
- `drawParentTile` crops a parent from `heldBitmap` with
  `CGImage.cropping(to:)`.
- Vector paths become `CGMutablePath`. Polygons fill with
  `fillPath(using: .evenOdd)`, strokes use round joins and caps, and
  points use `fillEllipse(in:)` and `strokeEllipse(in:)`.
- `invalidate` and `postInvalidate` both become `setNeedsDisplay` on the
  main actor.

Touches. `GestureRecognizer::process` in `gesture.rs` turns raw touch
points into pan, zoom, pinch, rotate and pitch, and `tv_map_touch` takes
those raw points. UIKit gesture recognizers duplicate that step, so
`MapView` overrides `touchesBegan`, `touchesMoved`,
`touchesEnded` and `touchesCancelled` with `isMultipleTouchEnabled` set.
`UITouch` has no integer id, so each touch gets a `UInt64` in
`touchesBegan`, removed when the touch ends. Points from
`location(in:)` are multiplied by `contentScaleFactor`. A finger lifted
while another stays down sends `TV_TOUCH_BEGIN` with the remaining
touches, as the `ACTION_POINTER_UP` branch does. After each touch the
zoom is clamped to `minZoom...maxZoom`, as `sendTouch` does.

Tile fetching. `TileFetcher` uses `URLSession.shared` with
`data(for:)`, the `User-Agent` header set on each `URLRequest` from
`tv_version`, and the request timeout at 15 seconds. The four-thread
`fetchers` pool becomes one task per tile with the in-flight sets
`inFlight` and `vectorInFlight` kept as Swift sets on the main actor.
`requestTile` passes `TileLoader.loadFirstAvailable` the tile and then
each parent up to `MAX_PARENT_LEVELS` that `heldBitmap` lacks, as
`tileAndMissingParentsLocked` does, and stores the first one found only
if its source is still the current `rasterSource`. `SourceTile.isReadable`
is `UIImage(data:) != nil` for raster tiles. For vector tiles it is
`tv_vector_cache_put` into a scratch map from `tv_map_create`, destroyed
after the call, as `isVectorTile` does.
`RegionStore` takes the fetch function, not a `TileFetcher`, and
`read` and `store` skip any file `isReadable` rejects.
`RegionStore.download` runs its tiles in a `TaskGroup` holding two at a
time, as `DOWNLOAD_THREADS` does, and calls the listener on the main
actor every 16 tiles.

Storage. `cacheDir/terravista-tiles` becomes
`Caches/terravista-tiles`, which iOS may purge, as Android may purge its
cache directory. `filesDir/terravista-regions` becomes
`Application Support/terravista-regions` with `isExcludedFromBackup`
set, since regions can be downloaded again and iCloud backs up
Application Support otherwise. `sourceKey` uses `Insecure.MD5` from
CryptoKit, `setLastModified` becomes the `.modificationDate` file
attribute, and `region.json` is written with `JSONEncoder` under the
same keys as Android, so the on-disk layout is the same on both.

Location. The Kotlin library reads no location provider, and
`setUserLocation` takes each fix from the app. The Swift library does
the same and does not link CoreLocation. The sample app has the
simulated walk of the Android sample's `startWalk`, and a button that
feeds `CLLocationManager` fixes into `setUserLocation`, with
`CLLocation.course` as the bearing.

## Package layout

SwiftPM resolves a package from a repository root, so `Package.swift`
is at the root of terravista and points into `ios/`.

```
Package.swift
ios/
  build-xcframework.sh
  include/module.modulemap
  Sources/TerraVista/*.swift
  Tests/TerraVistaTests/*.swift
  Tests/TerraVistaTests/Fixtures/   tile.png, sample.mvt
  Sample/TerraVistaSample.xcodeproj
  Sample/TerraVistaSample/          SwiftUI app, IPHONEOS_DEPLOYMENT_TARGET 16.0
  README.md
crates/terravista-ffi/
  cbindgen.toml
  include/terravista.h
```

```swift
// swift-tools-version:6.0
import PackageDescription

let ffi: Target = Context.environment["TERRAVISTA_LOCAL_FFI"] == nil
    ? .binaryTarget(
        name: "TerraVistaFFI",
        url: "https://github.com/GeoLang/terravista/releases/download/v0.5.0/TerraVistaFFI.xcframework.zip",
        checksum: "<swift package compute-checksum output>")
    : .binaryTarget(name: "TerraVistaFFI", path: "ios/build/TerraVistaFFI.xcframework")

let package = Package(
    name: "TerraVista",
    platforms: [.iOS(.v16)],
    products: [.library(name: "TerraVista", targets: ["TerraVista"])],
    targets: [
        .target(name: "TerraVista", dependencies: ["TerraVistaFFI"], path: "ios/Sources/TerraVista"),
        ffi,
        .testTarget(
            name: "TerraVistaTests",
            dependencies: ["TerraVista"],
            path: "ios/Tests/TerraVistaTests",
            resources: [.copy("Fixtures")]),
    ]
)
```

The binary target's name must match the XCFramework's module name,
`TerraVistaFFI`. `TERRAVISTA_LOCAL_FFI` points the package at the
XCFramework the build script just made. CI and the Apple silicon
MacBook set it, and apps that depend on the package do not. The sample
project references the package by local path. `sample.mvt` is copied
from `crates/terravista-core/tests/fixtures/`.

## CI

A job named `ios-macos`, one entry of the `ios` matrix job in `.github/workflows/ci.yml`. The name has to
contain `macos` for `rerun-unacquired-macos.yml` to rerun it when GitHub
finds no runner. It runs on `macos-26`, the arm64 image that is
`macos-latest`, which has Xcode 26.0.1 to 26.6, iOS 26.2, 26.4 and 26.5
runtimes, iPhone 17 devices, and rustup.

1. `sudo xcode-select -s /Applications/Xcode_26.6.app`, so an image
   update does not change the Xcode.
2. `rustup target add aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios`.
3. `cargo install cbindgen --version 0.29.4 --locked`, regenerate the
   header, `git diff --exit-code crates/terravista-ffi/include`.
4. `ios/build-xcframework.sh`.
5. `TERRAVISTA_LOCAL_FFI=1 xcodebuild -resolvePackageDependencies`, then
   fail if `TerraVistaFFI.xcframework.zip` was downloaded from the
   release URL, which shows the variable did not reach manifest
   evaluation. Building the first CI job settles this. If the variable
   does not reach it, this step is replaced by a `sed` that rewrites the
   `binaryTarget` line of `Package.swift` to the local path, and
   `Context.environment` is dropped from the manifest.
6. `TERRAVISTA_LOCAL_FFI=1 xcodebuild test -scheme TerraVista
   -destination 'platform=iOS Simulator,name=iPhone 17,OS=latest'`.
7. Build the sample for the x86_64 simulator:
   `xcodebuild build -project ios/Sample/TerraVistaSample.xcodeproj
   -scheme TerraVistaSample -destination 'generic/platform=iOS Simulator'
   ARCHS=x86_64 ONLY_ACTIVE_ARCH=NO`, with `TERRAVISTA_LOCAL_FFI=1`.
8. Fail unless `lipo -archs` on the app binary prints `x86_64` and
   `vtool -show-build` prints `minos 16.0`.
9. `ditto -c -k --keepParent` the `.app`, print the zip's size, and upload it with
   `actions/upload-artifact` as `TerraVistaSample-x86_64-simulator`.

A second job, `ios-intel-macos`, runs steps 1 to 6 on `macos-15-intel`,
GitHub's Intel image, so XCTest runs the x86_64 simulator slice in CI.
That image has Xcode 26.0.1 to 26.3, iOS 18.5 to 26.2 runtimes, iPhone
17 devices on the iOS 26 runtimes, and rustup. Step 1 selects
`Xcode_26.3.app`, the newest Xcode there, and step 6 runs with
`OS=26.2`. Simulator runtimes for Intel are the universal variant, which
an Intel Mac downloads by default.

New steps pin each action to a commit SHA, as the existing jobs do.

The existing `android` job still builds the AAR and runs
`TileLoaderTest`. The `android-natives` job checks that
`android/tools/native-source.sha256` matches the Rust and JNI sources,
and that rebuilt libraries export the same `tv_` and `Java_` symbols as
the committed ones. With `terravista_jni.c` including the generated
header, step 3 also covers the Android glue.

## Release

`.github/workflows/ios-release.yml`, run by hand with a `version` input,
on `macos-26` in a job named `release-macos`, with `contents: write`.
Step 1 runs before it in an Ubuntu job, `android-natives`, which also
rebuilds the Android libraries. `android/tools/native-source.sha256`
covers `Cargo.toml`, so a version bump without them fails CI on `master`.
`master` has no branch protection and no rulesets, so the job pushes its
commit and tag with `GITHUB_TOKEN`.

1. Set `version` in `[workspace.package]` of `Cargo.toml` to `<version>`,
   name the Unreleased section of the CHANGELOG after it and update
   `Cargo.lock`, so `tv_version` and the `TerraVista/<version>`
   user agent match the tag.
2. Build the XCFramework with `ios/build-xcframework.sh`.
3. `ditto -c -k --keepParent ios/build/TerraVistaFFI.xcframework
   TerraVistaFFI.xcframework.zip`, which puts the XCFramework at the zip
   root as SwiftPM requires.
4. `swift package compute-checksum TerraVistaFFI.xcframework.zip`.
5. Rewrite the `url` and `checksum` lines of `Package.swift` for
   `v<version>`, commit them with the version bump, tag `v<version>` and
   push both. The tag must contain the checksum of the zip attached to
   it, so the commit comes after the build. The zip is built from the
   bumped version, so the tagged sources match it.
6. `gh release create v<version> TerraVistaFFI.xcframework.zip` with the
   CHANGELOG entry as notes.
7. Download the asset from the release URL and fail unless its
   `shasum -a 256` equals the checksum. Xcode shows an error for a
   package whose archive does not match.

JitPack builds the Android library from the same tag, as it does now.

## Tests

`TerraVistaTests` runs in the simulator through `xcodebuild test`. The
network is the only boundary mocked: a `URLProtocol` subclass registered
with `URLProtocol.registerClass` serves `tile.png` and `sample.mvt` to
`URLSession.shared`. Each test exercises the real `MapView` and the real
Rust core.

- Drawing: a `MapView` at a fixed size, its tiles served by the mock,
  rendered with `layer.render(in:)`. The pixel at a known tile position
  has the fixture's colour, and at bearing 90 that colour has moved a
  quarter turn about the centre.
- Vector: with `sample.mvt` served and `setLayerStyle` giving a layer a
  solid fill, a pixel inside one of its polygons has that fill, and
  `visibleVectorLayers` lists the layer names the FFI tests use.
- Touches: a two-finger spread sent through the function the `touches`
  overrides call raises `zoom` and leaves it at most `maxZoom`. Lifting
  one finger then moving the other pans without a jump.
- Tile loading, as `TileLoaderTest` checks on Android: an error page
  answered with HTTP 200 is not stored, one already on disk is fetched
  again, a tile is stored under the source it was requested from, a
  saved parent stands in for a tile nothing serves, a parent is read
  from disk with no network, and a region does not save an error page.
- Tile zoom: with the camera zoomed past `maxTileZoom`, every tile
  requested from the mock is at `maxTileZoom`, as
  `test_tiles_stop_at_the_zoom_the_source_serves` checks in the FFI.
- Tile store: writes past `diskCacheSizeBytes` evict the least recently
  read tiles to 90 percent of the cap.
- Regions: `downloadRegion` stores every planned tile, `regions()` lists
  it with the tile count from `region.json`, `deleteRegion` removes it,
  a cancelled download reports `nil`, and a region over `maxRegionTiles`
  throws.
- Navigation: a route of fewer than two points returns false, fixes
  along a route advance `stepIndex` and return the step's instruction
  through `tv_nav_instruction`, and `.follow` centres the camera on
  `setUserLocation`.

## Parts

- [x] `cbindgen.toml` and the committed `terravista.h`, with the CI
      diff check.
- [ ] `terravista_jni.c` includes `terravista.h` and drops its own
      declarations. `android/tools/build-natives.sh` passes
      `-I crates/terravista-ffi/include` to clang, rebuilds the natives
      and rewrites `native-source.sha256`, and the symbol list is
      unchanged.
- [x] `ios/build-xcframework.sh` and `ios/include/module.modulemap`.
- [x] `Package.swift` with the local and release binary targets.
- [x] `MapView.swift`: camera, raster tiles, parent tiles, vector
      features, location dot, touches.
- [x] `CameraPosition.swift`, `Navigation.swift`.
- [x] `TileFetcher.swift`, `TileLoader.swift`, `TileStore.swift`,
      `RegionStore.swift`.
- [x] `MapViewRepresentable.swift`.
- [x] `TerraVistaTests` as under Tests.
- [x] The sample app: basemap menu, vector source, region download,
      simulated walk, CoreLocation button.
- [x] The `ios-macos` CI job with the x86_64 sample artifact, and the
      check that `TERRAVISTA_LOCAL_FFI` reaches the manifest.
- [x] The `ios-intel-macos` CI job running XCTest on the x86_64
      simulator.
- [ ] The sample artifact launched in the MacBook Air's iOS 16.2
      simulator.
- [x] `ios-release.yml` with the version bump, and a first release with
      the XCFramework zip.
- [x] `ios/README.md` with install and use, and the iOS lines in
      `README.md`, `docs/reference.md` (architecture, roadmap) and
      `CHANGELOG.md`.
- [ ] iOS in the `description` fields of `Cargo.toml` and
      `crates/terravista-ffi/Cargo.toml`. Both files are part of
      `native-source.sha256`, so this needs the Android libraries rebuilt.

## Sources

- Rust iOS targets: https://doc.rust-lang.org/rustc/platform-support/apple-ios.html
- XCFramework rules: https://developer.apple.com/documentation/xcode/creating-a-multiplatform-binary-framework-bundle
- Binary targets and checksums: https://developer.apple.com/documentation/xcode/distributing-binary-frameworks-as-swift-packages
- Xcode versions, macOS and deployment targets: https://developer.apple.com/xcode/system-requirements/
- Deployment target: https://developer.apple.com/documentation/xcode/running-code-on-a-specific-version
- Simulator runtime variants: https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components
- Rosetta through macOS 27: https://developer.apple.com/documentation/apple-silicon/about-the-rosetta-translation-environment
- Runner images: https://github.com/actions/runner-images, `images/macos/macos-26-arm64-Readme.md`, `images/macos/macos-15-Readme.md`
- Free personal team profiles expire after seven days: Apple Developer Forums reports, Apple documents no limit for free provisioning
- cbindgen releases and changes: https://crates.io/crates/cbindgen, https://github.com/mozilla/cbindgen/blob/master/CHANGES
- iOS 26.2 runtime size: https://developer.apple.com/forums/thread/812792
