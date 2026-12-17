#!/usr/bin/env bash
set -euo pipefail

ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-$HOME/android-ndk-r27c}"
NDK_BIN="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin"

cd "$(dirname "${BASH_SOURCE[0]}")/../terravista/src/main/jniLibs"

for library in */*.so; do
    "$NDK_BIN/llvm-nm" --dynamic "$library" |
        awk -v library="$library" '$NF ~ /^(tv_|Java_)/ { print library, $(NF - 1), $NF }'
done
