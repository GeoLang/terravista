#!/usr/bin/env bash
set -euo pipefail

export IPHONEOS_DEPLOYMENT_TARGET=16.0

cd "$(dirname "${BASH_SOURCE[0]}")/.."
BUILD=ios/build

rm -rf "$BUILD"
mkdir -p "$BUILD/include" "$BUILD/simulator"
cp crates/terravista-ffi/include/terravista.h ios/include/module.modulemap "$BUILD/include/"

for target in aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios; do
    cargo rustc --locked --release -p terravista-ffi --target "$target" --target-dir target \
        --crate-type staticlib
done

lipo -create \
    target/aarch64-apple-ios-sim/release/libterravista_ffi.a \
    target/x86_64-apple-ios/release/libterravista_ffi.a \
    -output "$BUILD/simulator/libterravista_ffi.a"

xcodebuild -create-xcframework \
    -library target/aarch64-apple-ios/release/libterravista_ffi.a -headers "$BUILD/include" \
    -library "$BUILD/simulator/libterravista_ffi.a" -headers "$BUILD/include" \
    -output "$BUILD/TerraVistaFFI.xcframework"
