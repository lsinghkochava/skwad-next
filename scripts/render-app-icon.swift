// Renders the flat app icon; usage: swift scripts/render-app-icon.swift <out.png> [pixels]
import AppKit
import SwiftUI

func hex(_ value: UInt32) -> Color {
    Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
}

struct Icon: View {
    private let tile = hex(0x1E1F22)
    private let blue = hex(0x8AB4F8)

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 185, style: .continuous).fill(tile).frame(width: 824, height: 824)
            circle(blue, diameter: 220, x: 352)
            circle(blue, diameter: 220, x: 672)
            circle(tile, diameter: 292, x: 512)
            circle(.white, diameter: 220, x: 512)
        }
        .frame(width: 1024, height: 1024)
    }

    private func circle(_ color: Color, diameter: CGFloat, x: CGFloat) -> some View {
        Circle().fill(color).frame(width: diameter, height: diameter).position(x: x, y: 512)
    }
}

let arguments = CommandLine.arguments
let output = arguments.count > 1 ? arguments[1] : "icon_1024.png"
let pixels = arguments.count > 2 ? Int(arguments[2])! : 1024
MainActor.assumeIsolated {
    let renderer = ImageRenderer(content: Icon())
    renderer.scale = CGFloat(pixels) / 1024
    guard let image = renderer.cgImage,
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        fatalError("render failed")
    }
    try! png.write(to: URL(fileURLWithPath: output))
}
