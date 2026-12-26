#!/usr/bin/env python3
"""将 1024x1024 原图按 macOS Squircle 规范和 Windows 11 规范分别生成 AppIcon.icns 与 AppIcon.ico
Windows .ico 采用 100% 兼容标准：16/24/32/48/64px 写入 Win32 原生 32-bit BGRA BMP/DIB，256px 写入 PNG。
"""
import pathlib
import struct
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
ICONS_DIR = ROOT / "shared" / "icons"
ICONS_DIR.mkdir(parents=True, exist_ok=True)

SWIFT_RENDERER = r"""
import AppKit
import CoreGraphics
import Foundation

let args = CommandLine.arguments
guard args.count == 5,
      let srcImg = NSImage(contentsOfFile: args[1]),
      let insetRatio = Double(args[3]),
      let radiusRatio = Double(args[4]) else {
    fputs("Usage: swift script <src> <dst.png> <insetRatio> <radiusRatio>\n", stderr)
    exit(1)
}

let size: CGFloat = 1024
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
rep.size = NSSize(width: size, height: size)

NSGraphicsContext.saveGraphicsState()
let ctx = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = ctx
let cg = ctx.cgContext
cg.interpolationQuality = .high

let inset = size * CGFloat(insetRatio)
let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let radius = rect.width * CGFloat(radiusRatio)
let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

if inset > 10 {
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    cg.addPath(path)
    cg.setFillColor(NSColor.black.cgColor)
    cg.fillPath()
    cg.restoreGState()
}

cg.saveGState()
cg.addPath(path)
cg.clip()
if let cgImage = srcImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
    cg.draw(cgImage, in: rect)
}
cg.restoreGState()

cg.saveGState()
cg.addPath(path)
cg.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
cg.setLineWidth(4.0)
cg.strokePath()
cg.restoreGState()

NSGraphicsContext.restoreGraphicsState()

let pngData = rep.representation(using: .png, properties: [:])!
try pngData.write(to: URL(fileURLWithPath: args[2]))
"""

SWIFT_ICO_BUILDER = r"""
import AppKit
import CoreGraphics
import Foundation

// 直接输出标准 Win32 ICO：16/24/32/48/64px 为未压缩 32-bit BGRA DIB（Windows 任务栏/资源管理器 100% 识别），256px 为 PNG
let args = CommandLine.arguments
guard args.count == 3,
      let srcImg = NSImage(contentsOfFile: args[1]),
      let srcCG = srcImg.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Usage: swift ico_builder <src_1024.png> <dst.ico>\n", stderr)
    exit(1)
}

func renderRGBA(size: Int) -> [UInt8] {
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    guard let ctx = CGContext(
        data: &pixels,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else { fatalError("CGContext failed") }
    ctx.interpolationQuality = .high
    ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
    ctx.draw(srcCG, in: CGRect(x: 0, y: 0, width: size, height: size))
    return pixels
}

func buildDIBEntry(size: Int) -> Data {
    let rgba = renderRGBA(size: size)
    var data = Data()
    // BITMAPINFOHEADER (40 bytes): biHeight = size * 2 (XOR + AND mask)
    func appendU16(_ v: UInt16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { data.append(contentsOf: $0) } }
    func appendU32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { data.append(contentsOf: $0) } }
    func appendI32(_ v: Int32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { data.append(contentsOf: $0) } }

    let xorSize = size * size * 4
    let andRowBytes = ((size + 31) / 32) * 4
    let andSize = andRowBytes * size

    appendU32(40)                  // biSize
    appendI32(Int32(size))         // biWidth
    appendI32(Int32(size * 2))     // biHeight (XOR + AND)
    appendU16(1)                   // biPlanes
    appendU16(32)                  // biBitCount
    appendU32(0)                   // biCompression (BI_RGB)
    appendU32(UInt32(xorSize + andSize)) // biSizeImage
    appendI32(0); appendI32(0); appendU32(0); appendU32(0)

    // Bottom-up BGRA pixels (unpremultiply alpha for clean Win32 rendering)
    for y in stride(from: size - 1, through: 0, by: -1) {
        for x in 0..<size {
            let i = (y * size + x) * 4
            let a = rgba[i + 3]
            var r = rgba[i]
            var g = rgba[i + 1]
            var b = rgba[i + 2]
            if a > 0 && a < 255 {
                let af = Double(a) / 255.0
                r = UInt8(min(255, Int(round(Double(r) / af))))
                g = UInt8(min(255, Int(round(Double(g) / af))))
                b = UInt8(min(255, Int(round(Double(b) / af))))
            }
            data.append(contentsOf: [b, g, r, a])
        }
    }

    // Bottom-up 1-bit AND mask (0 = opaque/use alpha, 1 = fully transparent)
    for y in stride(from: size - 1, through: 0, by: -1) {
        var row = [UInt8](repeating: 0, count: andRowBytes)
        for x in 0..<size {
            let a = rgba[(y * size + x) * 4 + 3]
            if a == 0 {
                row[x / 8] |= UInt8(1 << (7 - (x % 8)))
            }
        }
        data.append(contentsOf: row)
    }

    return data
}

func buildPNGEntry(size: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    ctx.cgContext.interpolationQuality = .high
    ctx.cgContext.draw(srcCG, in: CGRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let sizes = [16, 24, 32, 48, 64, 256]
var blobs: [(Int, Data)] = []
for s in sizes {
    blobs.append((s, s >= 256 ? buildPNGEntry(size: s) : buildDIBEntry(size: s)))
}

var out = Data()
func putU16(_ v: UInt16) { var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) } }
func putU32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) } }

putU16(0)
putU16(1)
putU16(UInt16(blobs.count))

var offset = UInt32(6 + 16 * blobs.count)
for (s, blob) in blobs {
    out.append(UInt8(s >= 256 ? 0 : s))
    out.append(UInt8(s >= 256 ? 0 : s))
    out.append(0)
    out.append(0)
    putU16(1)
    putU16(32)
    putU32(UInt32(blob.count))
    putU32(offset)
    offset += UInt32(blob.count)
}
for (_, blob) in blobs {
    out.append(blob)
}

try out.write(to: URL(fileURLWithPath: args[2]))
"""


def main():
    src = pathlib.Path(sys.argv[1]) if len(sys.argv) >= 2 else (ICONS_DIR / "app_icon_master.png")
    if not src.exists():
        raise SystemExit(f"Source icon not found: {src}")

    master_png = ICONS_DIR / "app_icon_master.png"
    if src.resolve() != master_png.resolve():
        subprocess.run(["/usr/bin/sips", "-s", "format", "png", "-z", "1024", "1024", str(src), "--out", str(master_png)], check=True, capture_output=True)

    with tempfile.TemporaryDirectory() as tmp:
        tmp_path = pathlib.Path(tmp)
        swift_file = tmp_path / "render_icon.swift"
        swift_file.write_text(SWIFT_RENDERER, encoding="utf-8")

        # 1. macOS .icns
        mac_base = tmp_path / "mac_1024.png"
        subprocess.run(["swift", str(swift_file), str(master_png), str(mac_base), "0.09765625", "0.2237"], check=True)

        iconset = tmp_path / "AppIcon.iconset"
        iconset.mkdir()
        mac_sizes = [
            (16, "icon_16x16.png"),
            (32, "icon_16x16@2x.png"),
            (32, "icon_32x32.png"),
            (64, "icon_32x32@2x.png"),
            (128, "icon_128x128.png"),
            (256, "icon_128x128@2x.png"),
            (256, "icon_256x256.png"),
            (512, "icon_256x256@2x.png"),
            (512, "icon_512x512.png"),
            (1024, "icon_512x512@2x.png"),
        ]
        for dim, fname in mac_sizes:
            subprocess.run(["/usr/bin/sips", "-s", "format", "png", "-z", str(dim), str(dim), str(mac_base), "--out", str(iconset / fname)], check=True, capture_output=True)

        icns_out = ICONS_DIR / "AppIcon.icns"
        res = subprocess.run(["/usr/bin/iconutil", "-c", "icns", str(iconset), "-o", str(icns_out)], capture_output=True, text=True)
        if res.returncode != 0:
            icns_chunks = []
            chunk_map = [
                (b"icp4", "icon_16x16.png"),
                (b"ic11", "icon_16x16@2x.png"),
                (b"icp5", "icon_32x32.png"),
                (b"ic12", "icon_32x32@2x.png"),
                (b"ic07", "icon_128x128.png"),
                (b"ic13", "icon_128x128@2x.png"),
                (b"ic08", "icon_256x256.png"),
                (b"ic14", "icon_256x256@2x.png"),
                (b"ic09", "icon_512x512.png"),
                (b"ic10", "icon_512x512@2x.png"),
            ]
            for tag, fname in chunk_map:
                blob = (iconset / fname).read_bytes()
                icns_chunks.append(tag + struct.pack(">I", 8 + len(blob)) + blob)
            body = b"".join(icns_chunks)
            icns_out.write_bytes(b"icns" + struct.pack(">I", 8 + len(body)) + body)
        print(f"OK macOS icon -> {icns_out} ({icns_out.stat().st_size} bytes)")

        # 2. Windows 100% 兼容 .ico (16/24/32/48/64px 为 Win32 32-bit DIB, 256px 为 PNG)
        win_base = tmp_path / "win_1024.png"
        subprocess.run(["swift", str(swift_file), str(master_png), str(win_base), "0.03", "0.21"], check=True)
        ico_swift = tmp_path / "ico_builder.swift"
        ico_swift.write_text(SWIFT_ICO_BUILDER, encoding="utf-8")
        ico_out = ICONS_DIR / "AppIcon.ico"
        subprocess.run(["swift", str(ico_swift), str(win_base), str(ico_out)], check=True)
        print(f"OK Windows icon -> {ico_out} ({ico_out.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
