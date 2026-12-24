#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="PulseBar"
APP_BUNDLE="${PROJECT_DIR}/${APP_NAME}.app"

cd "$PROJECT_DIR"
echo "==> Building ${APP_NAME} (release)..."
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
echo "==> Binary built at ${BIN_PATH}"

# Generate sleek native macOS .icns icon using Swift + CoreGraphics + iconutil
ICONSET_DIR="${PROJECT_DIR}/.build/AppIcon.iconset"
rm -rf "$ICONSET_DIR"
mkdir -p "$ICONSET_DIR"

swift - "$ICONSET_DIR" <<'SWIFT'
import AppKit

let outDir = CommandLine.arguments[1]
let sizes: [(String, CGFloat)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (filename, size) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(size),
        pixelsHigh: Int(size),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let inset = size * 0.08
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let radius = cardRect.width * 0.225
    let path = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)

    // Deep indigo -> electric violet gradient
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.14, green: 0.34, blue: 0.92, alpha: 1.0),
        NSColor(calibratedRed: 0.48, green: 0.24, blue: 0.94, alpha: 1.0)
    ])!
    grad.draw(in: path, angle: -45)

    // Subtle glass top gloss
    NSColor.white.withAlphaComponent(0.14).setStroke()
    path.lineWidth = max(1, size * 0.015)
    path.stroke()

    // Crisp pulse waveform
    let wave = NSBezierPath()
    let midY = size * 0.50
    let pts: [(CGFloat, CGFloat)] = [
        (0.20, 0.50),
        (0.34, 0.50),
        (0.41, 0.33),
        (0.49, 0.72),
        (0.57, 0.27),
        (0.64, 0.54),
        (0.70, 0.50),
        (0.80, 0.50)
    ]
    wave.move(to: NSPoint(x: size * pts[0].0, y: size * pts[0].1))
    for p in pts.dropFirst() {
        wave.line(to: NSPoint(x: size * p.0, y: size * p.1))
    }
    wave.lineWidth = max(1.6, size * 0.062)
    wave.lineCapStyle = .round
    wave.lineJoinStyle = .round
    NSColor.white.setStroke()
    wave.stroke()

    // Glowing green pulse dot
    let dotSize = size * 0.09
    let dotRect = NSRect(x: size * 0.76, y: midY - dotSize / 2, width: dotSize, height: dotSize)
    NSColor(calibratedRed: 0.28, green: 0.92, blue: 0.50, alpha: 1.0).setFill()
    NSBezierPath(ovalIn: dotRect).fill()

    NSGraphicsContext.restoreGraphicsState()

    let pngData = rep.representation(using: .png, properties: [:])!
    try pngData.write(to: URL(fileURLWithPath: "\(outDir)/\(filename)"))
}
SWIFT

rm -rf "$APP_BUNDLE"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

cp "$BIN_PATH" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
iconutil -c icns "$ICONSET_DIR" -o "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

cat > "${APP_BUNDLE}/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>PulseBar</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.pulsebar.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>PulseBar</string>
    <key>CFBundleDisplayName</key>
    <string>PulseBar</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.6.1</string>
    <key>CFBundleVersion</key>
    <string>261</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>PulseBar 需要蓝牙权限以一键连接或断开已配对的蓝牙耳机与音频设备。</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
</dict>
</plist>
PLIST

SIGN_IDENTITY="${PULSEBAR_SIGN_IDENTITY:--}"
if [ "$SIGN_IDENTITY" = "auto" ]; then
  if security find-identity -v -p codesigning 2>/dev/null | grep -Fq '"PulseBar Local Signer"'; then
    SIGN_IDENTITY="PulseBar Local Signer"
    echo "==> Auto-detected local signing identity: ${SIGN_IDENTITY}"
  else
    SIGN_IDENTITY="-"
    echo "==> Local signing identity not found; falling back to ad-hoc signing (-)"
  fi
fi

if [ "$SIGN_IDENTITY" != "-" ]; then
  echo "==> Codesigning with identity: ${SIGN_IDENTITY} (hardened runtime)"
  codesign --force --deep --options runtime --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
else
  echo "==> Codesigning with ad-hoc identity (-)"
  codesign --force --deep --sign - "$APP_BUNDLE"
fi
echo "==> Packaged cleanly at: ${APP_BUNDLE}"
ls -lh "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
