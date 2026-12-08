#!/usr/bin/env bash
# Builds Hindsight.app and a zip of it for GitHub Releases.
#
#   scripts/build-app.sh                 # release build in build/
#   VERSION=1.2.0 scripts/build-app.sh   # set the version
#   CONFIGURATION=debug scripts/build-app.sh
#   ARCHS="arm64" scripts/build-app.sh   # one architecture only
#   OUT=build/debug scripts/build-app.sh # another output folder
set -euo pipefail

cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.0.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
CONFIGURATION="${CONFIGURATION:-release}"
ARCHS="${ARCHS:-arm64 x86_64}"
OUT="${OUT:-build}"
APP="$OUT/Hindsight.app"
ZIP="$OUT/Hindsight-$VERSION.zip"

binaries=()
for arch in $ARCHS; do
  echo "==> Building $CONFIGURATION for $arch"
  swift build -c "$CONFIGURATION" --arch "$arch" --scratch-path ".build/$arch" --product Hindsight
  binaries+=("$(swift build -c "$CONFIGURATION" --arch "$arch" --scratch-path ".build/$arch" --product Hindsight --show-bin-path)/Hindsight")
done

echo "==> Assembling $APP"
rm -rf "$APP" "$ZIP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [ "${#binaries[@]}" -gt 1 ]; then
  lipo -create "${binaries[@]}" -output "$APP/Contents/MacOS/Hindsight"
else
  cp "${binaries[0]}" "$APP/Contents/MacOS/Hindsight"
fi

sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" Support/Info.plist > "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp -R Resources/Renderer "$APP/Contents/Resources/Renderer"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE"

echo "==> Signing (ad hoc)"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --strict "$APP"

echo "==> Zipping $ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

lipo -info "$APP/Contents/MacOS/Hindsight"
echo "Done: $APP"
echo "      $ZIP"
