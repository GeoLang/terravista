#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

find Cargo.toml crates/*/Cargo.toml crates/*/src android/terravista/src/main/jni -type f -print0 |
    sort -z | xargs -0 sha256sum | sha256sum | cut -d ' ' -f 1
