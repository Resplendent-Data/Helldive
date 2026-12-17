#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "Building Helldive (release)..."
swift build -c release

APP_DIR="$ROOT_DIR/dist/Helldive.app"
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

cp "$ROOT_DIR/.build/release/Helldive" "$APP_DIR/Contents/MacOS/Helldive"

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
    <key>CFBundleExecutable</key>
    <string>Helldive</string>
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
    <key>LSMinimumSystemVersion</key>
    <string>15.0</string>
    <key>LSUIElement</key>
    <true/>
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
echo "Built: $APP_DIR"
echo "Launch with: open \"$APP_DIR\""
