#!/bin/zsh
# VDMac.app をビルドして build/ に置く
set -euo pipefail

cd "${0:A:h}"

# 署名に使う証明書の名前。ビルドごとに同じ証明書で署名しないと macOS が別アプリとみなし権限が外れる
SIGN_IDENTITY="${SIGN_IDENTITY:-vdmac-local}"

APP=build/VDMac.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/"
cp -R icons "$APP/Contents/Resources/"
swiftc -O Sources/*.swift -o "$APP/Contents/MacOS/VDMac"
codesign --force --sign "$SIGN_IDENTITY" "$APP"

echo "built: $PWD/$APP"
