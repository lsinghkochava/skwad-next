// Renders the app icon at 1024px; usage: swift scripts/render-app-icon.swift <out.png>
import AppKit
import SwiftUI

func hex(_ value: UInt32) -> Color {
    Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
}

struct GlassCard: View {
    let width: CGFloat
    let height: CGFloat
    let fill: Double
    let stroke: Double

    var body: some View {
        RoundedRectangle(cornerRadius: 44, style: .continuous)
            .fill(LinearGradient(colors: [.white.opacity(fill * 1.3), .white.opacity(fill * 0.7)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(RoundedRectangle(cornerRadius: 44, style: .continuous).strokeBorder(.white.opacity(stroke), lineWidth: 3))
            .frame(width: width, height: height)
    }
}

struct Prompt: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: 0))
        path.addLine(to: CGPoint(x: 64, y: 52))
        path.addLine(to: CGPoint(x: 0, y: 104))
        path.move(to: CGPoint(x: 112, y: 104))
        path.addLine(to: CGPoint(x: 196, y: 104))
        return path
    }
}

struct Icon: View {
    private let squircle = RoundedRectangle(cornerRadius: 186, style: .continuous)

    var body: some View {
        ZStack {
            squircle
                .fill(hex(0x060708))
                .overlay(
                    squircle.fill(EllipticalGradient(colors: [hex(0x3556D8), hex(0x1D2E80).opacity(0.7), .clear],
                                                     center: .init(x: 0.55, y: 0.62), startRadiusFraction: 0, endRadiusFraction: 0.68))
                )
                .overlay(squircle.strokeBorder(.white.opacity(0.14), lineWidth: 3))
                .frame(width: 824, height: 824)
                .shadow(color: .black.opacity(0.35), radius: 24, y: 12)

            GlassCard(width: 460, height: 300, fill: 0.08, stroke: 0.28)
                .rotationEffect(.degrees(-12))
                .offset(x: -50, y: -150)
            GlassCard(width: 460, height: 300, fill: 0.10, stroke: 0.30)
                .rotationEffect(.degrees(8))
                .offset(x: 60, y: -110)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 44, style: .continuous)
                    .fill(LinearGradient(colors: [hex(0x1B2668), hex(0x2D47B8)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 540, height: 378)
                GlassCard(width: 540, height: 378, fill: 0.20, stroke: 0.75)
                HStack(spacing: 14) {
                    Circle().fill(hex(0xF26B6B)).frame(width: 18, height: 18)
                    Circle().fill(hex(0xF2B35B)).frame(width: 18, height: 18)
                    Circle().fill(hex(0x5ED9A6)).frame(width: 18, height: 18)
                }
                .offset(x: 34, y: 34)
                Prompt()
                    .stroke(.white, style: StrokeStyle(lineWidth: 28, lineCap: .round, lineJoin: .round))
                    .frame(width: 200, height: 110)
                    .offset(x: 68, y: 158)
            }
            .frame(width: 540, height: 378)
            .shadow(color: .black.opacity(0.25), radius: 20, y: 10)
            .offset(x: -2, y: 81)
        }
        .frame(width: 1024, height: 1024)
    }
}

let output = CommandLine.arguments.dropFirst().first ?? "icon_1024.png"
MainActor.assumeIsolated {
    let renderer = ImageRenderer(content: Icon())
    renderer.scale = 1
    guard let image = renderer.cgImage,
          let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
        fatalError("render failed")
    }
    try! png.write(to: URL(fileURLWithPath: output))
}
