#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_NAME="NearbyShareMac"
BUNDLE_DIR="$ROOT_DIR/dist/${APP_NAME}.app"
CONTENTS_DIR="$BUNDLE_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
ICONSET_DIR="$ROOT_DIR/.build/AppIcon.iconset"

cd "$ROOT_DIR"

if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

echo "==> Building release binary..."
mkdir -p /tmp/swift-cache /tmp/swift-tmp
env -u DARWIN_USER_CACHE_DIR TMPDIR=/tmp/swift-tmp CLANG_MODULE_CACHE_PATH=/tmp/swift-cache \
  swift build -c release --disable-sandbox -Xswiftc -module-cache-path -Xswiftc /tmp/swift-cache

BIN_PATH="$(env -u DARWIN_USER_CACHE_DIR TMPDIR=/tmp/swift-tmp CLANG_MODULE_CACHE_PATH=/tmp/swift-cache \
  swift build -c release --disable-sandbox --show-bin-path)/${APP_NAME}"

if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: compiled binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> Generating custom AppIcon.icns..."
rm -rf "$BUNDLE_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

ICON_GENERATOR_SWIFT="$ROOT_DIR/.build/gen_icon.swift"
cat > "$ICON_GENERATOR_SWIFT" << 'EOF'
import AppKit
import CoreGraphics

let outputIcnsPath = CommandLine.arguments[1]
let entries: [(Int, String)] = [
    (16, "icp4"),
    (32, "ic11"),
    (32, "icp5"),
    (64, "ic12"),
    (128, "ic07"),
    (256, "ic13"),
    (256, "ic08"),
    (512, "ic14"),
    (512, "ic09"),
    (1024, "ic10")
]

func renderIcon(px: Int) -> Data? {
    let s = CGFloat(px)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let ctx = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else {
        return nil
    }

    let rect = CGRect(x: 0, y: 0, width: s, height: s)
    let inset = s * 0.06
    let cardRect = rect.insetBy(dx: inset, dy: inset)
    let corner = s * 0.22
    let path = CGPath(roundedRect: cardRect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let colors = [
        CGColor(red: 0.08, green: 0.45, blue: 0.98, alpha: 1.0),
        CGColor(red: 0.03, green: 0.72, blue: 0.62, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(
            grad,
            start: CGPoint(x: 0, y: s),
            end: CGPoint(x: s, y: 0),
            options: []
        )
    }
    ctx.restoreGState()

    ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.95))
    ctx.setLineWidth(max(1.5, s * 0.075))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)

    let yTop = s * 0.60
    let xLeft = s * 0.27
    let xRight = s * 0.73
    let head = s * 0.12
    ctx.beginPath()
    ctx.move(to: CGPoint(x: xLeft, y: yTop))
    ctx.addLine(to: CGPoint(x: xRight, y: yTop))
    ctx.move(to: CGPoint(x: xRight - head, y: yTop + head))
    ctx.addLine(to: CGPoint(x: xRight, y: yTop))
    ctx.addLine(to: CGPoint(x: xRight - head, y: yTop - head))
    ctx.strokePath()

    let yBot = s * 0.40
    ctx.beginPath()
    ctx.move(to: CGPoint(x: xRight, y: yBot))
    ctx.addLine(to: CGPoint(x: xLeft, y: yBot))
    ctx.move(to: CGPoint(x: xLeft + head, y: yBot + head))
    ctx.addLine(to: CGPoint(x: xLeft, y: yBot))
    ctx.addLine(to: CGPoint(x: xLeft + head, y: yBot - head))
    ctx.strokePath()

    return rep.representation(using: .png, properties: [:])
}

var body = Data()
for (px, osType) in entries {
    if let pngData = renderIcon(px: px) {
        body.append(contentsOf: osType.utf8.prefix(4))
        var chunkLen = UInt32(8 + pngData.count).bigEndian
        withUnsafeBytes(of: &chunkLen) { body.append(contentsOf: $0) }
        body.append(pngData)
    }
}

var icns = Data("icns".utf8)
var totalLen = UInt32(8 + body.count).bigEndian
withUnsafeBytes(of: &totalLen) { icns.append(contentsOf: $0) }
icns.append(body)
try icns.write(to: URL(fileURLWithPath: outputIcnsPath))
EOF

env -u DARWIN_USER_CACHE_DIR TMPDIR=/tmp/swift-tmp CLANG_MODULE_CACHE_PATH=/tmp/swift-cache \
  swift -module-cache-path /tmp/swift-cache "$ICON_GENERATOR_SWIFT" "$RESOURCES_DIR/AppIcon.icns"

echo "==> Assembling $BUNDLE_DIR..."
cp "$BIN_PATH" "$MACOS_DIR/$APP_NAME"
chmod +x "$MACOS_DIR/$APP_NAME"

cat > "$CONTENTS_DIR/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>Nearby Share</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Any File or Folder</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.item</string>
                <string>public.data</string>
                <string>public.content</string>
            </array>
        </dict>
    </array>
    <key>CFBundleExecutable</key>
    <string>NearbyShareMac</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.nearbysharemac.app</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Nearby Share</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>Nearby Share uses Bluetooth Low Energy to wake up Quick Share on nearby Samsung and Android devices.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_FC9F5ED42C8A._tcp</string>
    </array>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Nearby Share uses your local Wi-Fi network to discover and transfer files directly with your Samsung and Android devices.</string>
</dict>
</plist>
EOF

plutil -lint "$CONTENTS_DIR/Info.plist"
codesign --force --deep --sign - "$BUNDLE_DIR"
codesign --verify --deep --strict -v "$BUNDLE_DIR"

echo "==> Done! App bundle created at: $BUNDLE_DIR"
