#!/bin/bash
# Builds HairGuard in release mode and packages it as a proper .app bundle.
# A real .app bundle (with Info.plist) is required for macOS to grant camera
# and notification permissions — a raw command-line binary cannot get them.
set -euo pipefail

cd "$(dirname "$0")"

APP_NAME="HairGuard"
BUILD_DIR=".build/release"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"

echo "==> Building release binary..."
swift build -c release

echo "==> Assembling $APP_NAME.app..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BUILD_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
cp -R Sources/HairGuard/Resources/*.lproj "$APP_BUNDLE/Contents/Resources/"

echo "==> Compiling CoreML hair segmentation model..."
xcrun coremlcompiler compile "Resources/HairSegmenter.mlpackage" "$APP_BUNDLE/Contents/Resources"

echo "==> Ad-hoc code signing..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "==> Done."
echo ""
echo "App bundle: $APP_BUNDLE"
echo ""
echo "First launch steps:"
echo "  1. open \"$APP_BUNDLE\""
echo "  2. macOS will prompt for Camera access — click Allow."
echo "  3. macOS will prompt for Notifications — click Allow."
echo "  4. Since the app is not notarized, if Gatekeeper blocks it, go to"
echo "     System Settings > Privacy & Security and click \"Open Anyway\"."
echo ""
echo "To reinstall to /Applications for easier access, run:"
echo "  cp -R \"$APP_BUNDLE\" /Applications/"
