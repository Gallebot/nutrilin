// Dibuja el icono de la app de forma reproducible (sin dependencias):  swift tools/make_icon.swift
import AppKit

let size = 1024.0
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let dir = root.appendingPathComponent("Nutrilin/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

// Fondo: degradado verde
let colors = [NSColor(red: 0.04, green: 0.36, blue: 0.27, alpha: 1).cgColor, NSColor(red: 0.16, green: 0.62, blue: 0.43, alpha: 1).cgColor]
let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: size, y: size), options: [])

// Plato
ctx.setFillColor(NSColor(white: 1, alpha: 0.96).cgColor)
ctx.fillEllipse(in: CGRect(x: 212, y: 212, width: 600, height: 600))
ctx.setFillColor(NSColor(red: 0.90, green: 0.96, blue: 0.93, alpha: 1).cgColor)
ctx.fillEllipse(in: CGRect(x: 292, y: 292, width: 440, height: 440))

// Hoja
let leaf = CGMutablePath()
leaf.move(to: CGPoint(x: 400, y: 380))
leaf.addCurve(to: CGPoint(x: 640, y: 660), control1: CGPoint(x: 380, y: 560), control2: CGPoint(x: 500, y: 660))
leaf.addCurve(to: CGPoint(x: 400, y: 380), control1: CGPoint(x: 660, y: 500), control2: CGPoint(x: 560, y: 380))
ctx.addPath(leaf)
ctx.setFillColor(NSColor(red: 0.13, green: 0.58, blue: 0.40, alpha: 1).cgColor)
ctx.fillPath()
ctx.setStrokeColor(NSColor(white: 1, alpha: 0.9).cgColor)
ctx.setLineWidth(14)
ctx.setLineCap(.round)
ctx.move(to: CGPoint(x: 420, y: 400)); ctx.addLine(to: CGPoint(x: 620, y: 640)); ctx.strokePath()

// Gota naranja (alcohol/bebidas) como acento
ctx.setFillColor(NSColor(red: 0.95, green: 0.56, blue: 0.24, alpha: 1).cgColor)
ctx.fillEllipse(in: CGRect(x: 690, y: 690, width: 110, height: 110))

NSGraphicsContext.current = nil
try rep.representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("AppIcon.png"))
let contents = """
{"images":[{"filename":"AppIcon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}
"""
try contents.write(to: dir.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print(dir.appendingPathComponent("AppIcon.png").path)
