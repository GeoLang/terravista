# TerraVista

[![CI](https://github.com/GeoLang/terravista/actions/workflows/ci.yml/badge.svg)](https://github.com/GeoLang/terravista/actions)
[![License: AGPL-3.0](https://img.shields.io/badge/License-AGPL--3.0-blue.svg)](LICENSE)
[![Rust](https://img.shields.io/badge/Rust-2024_edition-orange.svg)](https://www.rust-lang.org/)

TerraVista is a mobile map SDK for Android and iOS. The Rust core handles the
camera, gestures, tile caching, MVT decoding and turn-by-turn navigation. The
Kotlin `MapView` fetches tiles over HTTP and draws raster and vector tiles on
Canvas. The Swift `MapView` does the same with Core Graphics, and is not in a
release yet.

## Quick Start

Add [JitPack](https://jitpack.io/) to your Gradle repositories and add the
library to the app's dependencies:

```kotlin
implementation("com.github.GeoLang:terravista:0.4.1")
```

See the [Android guide](android/README.md) for `MapView` setup. To try the
included sample, configure JDK 17 or 21, Android SDK 35, and Build Tools 35.0.0.
Connect an Android device or emulator and run `./gradlew :sample:installDebug`
from `android/`.

On iOS 16 and later TerraVista is a Swift package. See the
[iOS guide](ios/README.md).

## FFI API Reference

The [C ABI reference](docs/reference.md#ffi-api-reference) lists the functions
used by hosts that call the Rust core directly. The header is
[`terravista.h`](crates/terravista-ffi/include/terravista.h).

## Documentation

- [Features and platform limits](docs/reference.md#features)
- [Building from source and cross-compiling for Android](docs/reference.md#building)
- [GitHub Pages](https://geolang.github.io/terravista/)

## License

AGPL-3.0-or-later, see [LICENSE](LICENSE).

Copyright (C) 2026 Grok Image Compression Inc.
