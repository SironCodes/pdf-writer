#!/bin/bash
# Builds PDFWriter.app without Xcode, using only Apple's Command Line Tools.
# Usage: ./build.sh          (then: open build/PDFWriter.app)
set -euo pipefail
cd "$(dirname "$0")"

APP="build/PDFWriter.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

# Compile every Swift file under PDFWriter/ into one executable.
find PDFWriter -name '*.swift' -print0 | xargs -0 swiftc \
    -O \
    -swift-version 5 \
    -target arm64-apple-macos14.0 \
    -sdk "$(xcrun --show-sdk-path)" \
    -module-name PDFWriter \
    -o "$APP/Contents/MacOS/PDFWriter"

cp Support/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Ad-hoc signature ("-"): lets the app run on this Mac. It is not a Developer ID signature,
# so the app cannot be distributed to other people this way.
codesign --force --sign - "$APP"

echo "Built $APP"
