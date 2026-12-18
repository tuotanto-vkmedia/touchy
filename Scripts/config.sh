#!/bin/bash
# Single place for the product name and bundle identifier used by the scripts.
NAME="Touchy"
BUNDLE_ID="${BUNDLE_ID:-fi.vkmedia.touchy}"
VERSION="${VERSION:-1.0.1}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST="$ROOT/dist"
APP="$DIST/$NAME.app"
