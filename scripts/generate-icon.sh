#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_ICNS="${1:-$PROJECT_DIR/Resources/AppIcon.icns}"
PREVIEW_PNG="${2:-}"

mkdir -p "$(dirname "$OUT_ICNS")"
TMP_DIR="$(mktemp -d /tmp/envlauncher-flat-icon.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat <<'SWIFT' > "$TMP_DIR/gen_flat_icns.swift"
import AppKit
import Foundation

let outIcnsPath = CommandLine.arguments[1]
let previewPngPath = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : ""

/// Renders a 100% flat (ZERO gradients) macOS squircle icon:
/// - Solid deep slate background (#182235)
/// - Crisp flat inner terminal card (#23314B) with subtle solid 1-tone border (#344769)
/// - Pure white bold "$_" monospace glyph + solid emerald isolation pill (#22C55E)
func renderFlatPNG(px: Int) -> Data {
    let rep = NSBitmapImageRep(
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
    )!
    rep.size = NSSize(width: px, height: px)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(px)
    let inset = s * 0.08
    let outerRect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let outerRadius = outerRect.width * 0.225

    // 1. Solid flat outer squircle (#182235) — zero gradients
    let outerPath = NSBezierPath(roundedRect: outerRect, xRadius: outerRadius, yRadius: outerRadius)
    NSColor(calibratedRed: 0.094, green: 0.133, blue: 0.208, alpha: 1.0).setFill()
    outerPath.fill()

    // 2. Solid flat inner panel (#23314B) with solid stroke (#344769)
    let innerInset = s * 0.18
    let innerRect = NSRect(x: innerInset, y: innerInset, width: s - innerInset * 2, height: s - innerInset * 2)
    let innerRadius = innerRect.width * 0.16
    let innerPath = NSBezierPath(roundedRect: innerRect, xRadius: innerRadius, yRadius: innerRadius)
    NSColor(calibratedRed: 0.137, green: 0.192, blue: 0.294, alpha: 1.0).setFill()
    innerPath.fill()
    NSColor(calibratedRed: 0.204, green: 0.278, blue: 0.412, alpha: 1.0).setStroke()
    innerPath.lineWidth = max(1.0, s * 0.014)
    innerPath.stroke()

    // 3. Flat solid titlebar dots (subtle slate) at top-left of inner card
    let dotD = s * 0.042
    let dotY = innerRect.maxY - s * 0.095
    let dotStartX = innerRect.minX + s * 0.07
    let dotColors: [NSColor] = [
        NSColor(calibratedRed: 0.937, green: 0.325, blue: 0.314, alpha: 1.0), // flat coral
        NSColor(calibratedRed: 0.961, green: 0.651, blue: 0.137, alpha: 1.0), // flat amber
        NSColor(calibratedRed: 0.133, green: 0.773, blue: 0.369, alpha: 1.0)  // flat emerald
    ]
    for (idx, color) in dotColors.enumerated() {
        let x = dotStartX + CGFloat(idx) * (dotD * 1.55)
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: x, y: dotY, width: dotD, height: dotD)).fill()
    }

    // 4. Crisp solid white "$_" glyph
    let font = NSFont.monospacedSystemFont(ofSize: s * 0.29, weight: .bold)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.white
    ]
    let glyph = NSAttributedString(string: "$_", attributes: attrs)
    let glyphSize = glyph.size()
    let glyphOrigin = NSPoint(
        x: (s - glyphSize.width) / 2.0,
        y: innerRect.minY + (innerRect.height - s * 0.12 - glyphSize.height) / 2.0 + s * 0.02
    )
    glyph.draw(at: glyphOrigin)

    // 5. Solid flat emerald accent bar at bottom of inner card (symbolizing isolated env injection)
    let pillW = innerRect.width * 0.38
    let pillH = max(2.0, s * 0.045)
    let pillRect = NSRect(
        x: (s - pillW) / 2.0,
        y: innerRect.minY + s * 0.065,
        width: pillW,
        height: pillH
    )
    NSColor(calibratedRed: 0.133, green: 0.773, blue: 0.369, alpha: 1.0).setFill()
    NSBezierPath(roundedRect: pillRect, xRadius: pillH / 2.0, yRadius: pillH / 2.0).fill()

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
    var be = value.bigEndian
    data.append(Data(bytes: &be, count: 4))
}

let entries: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("ic11", 32),
    ("ic12", 64),
    ("ic07", 128),
    ("ic13", 256),
    ("ic08", 256),
    ("ic14", 512),
    ("ic09", 512),
    ("ic10", 1024)
]

var body = Data()
var png512 = Data()
for (fourCC, px) in entries {
    let png = renderFlatPNG(px: px)
    if px == 512 && png512.isEmpty { png512 = png }
    body.append(Data(fourCC.utf8))
    appendUInt32BE(&body, UInt32(8 + png.count))
    body.append(png)
}

var icns = Data("icns".utf8)
appendUInt32BE(&icns, UInt32(8 + body.count))
icns.append(body)
try icns.write(to: URL(fileURLWithPath: outIcnsPath))

if !previewPngPath.isEmpty && !png512.isEmpty {
    try png512.write(to: URL(fileURLWithPath: previewPngPath))
}
SWIFT

if [[ -n "$PREVIEW_PNG" ]]; then
  swift "$TMP_DIR/gen_flat_icns.swift" "$OUT_ICNS" "$PREVIEW_PNG"
else
  swift "$TMP_DIR/gen_flat_icns.swift" "$OUT_ICNS"
fi

echo "==> Generated flat (zero-gradient) icon: $OUT_ICNS"
