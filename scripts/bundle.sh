#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "Building Helldive (release)..."
swift build -c release

ICON_FILE="$ROOT_DIR/Resources/AppIcon.icns"
if [ ! -f "$ICON_FILE" ] && [ -f "$ROOT_DIR/scripts/generate-icon.swift" ]; then
    echo "Generating AppIcon.icns..."
    swift "$ROOT_DIR/scripts/generate-icon.swift" "$ICON_FILE"
fi

APP_DIR="$ROOT_DIR/dist/Helldive.app"
mkdir -p "$ROOT_DIR/dist"
touch "$ROOT_DIR/dist/.metadata_never_index"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$ROOT_DIR/.build/release/Helldive" "$APP_DIR/Contents/MacOS/Helldive"

if [ -f "$ICON_FILE" ]; then
    cp "$ICON_FILE" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

# Copy any SwiftPM resource bundles (e.g. FluidUse / FluidAudio) into Contents/Resources
for b in "$ROOT_DIR"/.build/release/*.bundle; do
    if [ -d "$b" ]; then
        cp -R "$b" "$APP_DIR/Contents/Resources/"
    fi
done

cat > "$APP_DIR/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Helldive</string>
    <key>CFBundleExecutable</key>
    <string>Helldive</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.helldive.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Helldive</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Resplendent Data</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Helldive watches your screen locally via ScreenCaptureKit to feed your local vision model.</string>
    <key>NSAppleEventsUsageDescription</key>
    <string>Helldive uses macOS Accessibility to inspect UI elements and execute cooperative cursor actions.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Helldive listens locally on your Mac via Apple Neural Engine (Silero VAD + Parakeet) for continuous hands-free voice control.</string>
</dict>
</plist>
EOF

SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development:/{print $2; exit}')"
if [ -n "$SIGN_ID" ]; then
    echo "Signing with: $SIGN_ID"
    codesign --force --deep --sign "$SIGN_ID" "$APP_DIR"
else
    codesign --force --deep --sign - "$APP_DIR"
fi

INSTALL_DIR="/Applications/Helldive.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -w "/Applications" ]; then
    echo "Installing to $INSTALL_DIR..."
    rm -rf "$INSTALL_DIR"
    ditto "$APP_DIR" "$INSTALL_DIR"
    if [ -x "$LSREGISTER" ]; then
        "$LSREGISTER" -u "$APP_DIR" 2>/dev/null || true
        "$LSREGISTER" -f "$INSTALL_DIR" 2>/dev/null || true
    fi
    mdimport "$INSTALL_DIR" 2>/dev/null || true
    echo "Installed: $INSTALL_DIR"
else
    echo "Warning: /Applications is not writable; built bundle left at $APP_DIR"
fi

echo "Built: $APP_DIR"
echo "Launch with: open -a Helldive"
