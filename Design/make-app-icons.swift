// Builds the Mac icon and the icon picker artwork from the default iOS icon and optional alternate deliveries:
// - --set: "iOS App Icons PNG Set", whose 02_1024x1024_FullBleed_PNG/NN_Name_1024x1024.png are opaque full-square
//   masters.
// The set supplies the three alternates. The default comes from the checked-in iOS AppIcon.
// Usage: swift Design/make-app-icons.swift [--set <folder>]
// Writes the macOS default, the iOS alternates and the shared artwork for the picker and Mac Dock.
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Keep in step with AppIconChoice.
let setIcons = [("05_SealMusic", "SealMusic"), ("06_ShibaManga", "ShibaManga"), ("07_CatCinema", "CatCinema")]
let primary = "MediaPocketPurple"

let arguments = Array(CommandLine.arguments.dropFirst())
guard arguments.isEmpty || (arguments.count == 2 && arguments[0] == "--set") else {
    FileHandle.standardError.write(Data("usage: swift Design/make-app-icons.swift [--set <folder>]\n".utf8))
    exit(2)
}
let iosCatalog = URL(fileURLWithPath: "Config/iOS/Assets.xcassets")
let macCatalog = URL(fileURLWithPath: "Config/macOS/Assets.xcassets")
let artCatalog = URL(fileURLWithPath: "Config/AppIcons.xcassets")
let manager = FileManager.default

func load(_ url: URL) -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        fatalError("Can't read \(url.path)")
    }
    return image
}

func write(_ image: CGImage, to url: URL) {
    try! manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("Can't write \(url.path)") }
}

func writeJSON(_ object: Any, to url: URL) {
    try! manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    try! (data + Data("\n".utf8)).write(to: url)
}

/// `image` drawn at `size` px, opaque (the App Store refuses icons with alpha) unless `alpha`.
func render(size: Int, alpha: Bool = false, _ draw: (CGContext) -> Void) -> CGImage {
    let info = alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info)!
    context.interpolationQuality = .high
    draw(context)
    return context.makeImage()!
}

func scaled(_ image: CGImage, to size: Int) -> CGImage {
    render(size: size) { $0.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size)) }
}

/// The Mac's icon plate, as Apple's template has it: an 824 pt rounded square in a 1024 pt canvas, corner radius 185,
/// with a soft shadow under it. AppIcons.dockImage draws the same.
func macPlate(_ art: CGImage) -> CGImage {
    render(size: 1024, alpha: true) { context in
        let body = CGRect(x: 100, y: 100, width: 824, height: 824)
        let plate = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
        context.addPath(plate)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fillPath()
        context.restoreGState()
        context.addPath(plate)
        context.clip()
        context.draw(art, in: body)
    }
}

func iosIconSet(_ image: CGImage, at folder: URL) {
    if manager.fileExists(atPath: folder.path) { try! manager.removeItem(at: folder) }
    write(scaled(image, to: 1024), to: folder.appendingPathComponent("AppIcon.png"))
    writeJSON([
        "images": [["filename": "AppIcon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]],
        "info": ["author": "xcode", "version": 1],
    ], to: folder.appendingPathComponent("Contents.json"))
}

func artSet(_ image: CGImage, name: String) {
    let folder = artCatalog.appendingPathComponent("AppIconArt-\(name).imageset")
    if manager.fileExists(atPath: folder.path) { try! manager.removeItem(at: folder) }
    write(scaled(image, to: 512), to: folder.appendingPathComponent("art.png"))
    writeJSON([
        "images": [["filename": "art.png", "idiom": "universal"]],
        "info": ["author": "xcode", "version": 1],
    ], to: folder.appendingPathComponent("Contents.json"))
}

writeJSON(["info": ["author": "xcode", "version": 1]], to: artCatalog.appendingPathComponent("Contents.json"))

func makeAlternate(_ master: CGImage, name: String) {
    guard master.width == 1024, master.height == 1024 else { fatalError("\(name) is not 1024 × 1024") }
    let set = "AppIcon-\(name)"
    iosIconSet(master, at: iosCatalog.appendingPathComponent("\(set).appiconset"))
    artSet(master, name: name)
    print("\(name) → \(set)")
}

let master = load(iosCatalog.appendingPathComponent("AppIcon.appiconset/AppIcon.png"))
guard master.width == 1024, master.height == 1024 else { fatalError("AppIcon.png is not 1024 × 1024") }
artSet(master, name: primary)
let plate = macPlate(master)
let macIconSet = macCatalog.appendingPathComponent("AppIcon.appiconset")
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = points * scale
        let image = render(size: size, alpha: true) { $0.draw(plate, in: CGRect(x: 0, y: 0, width: size, height: size)) }
        write(image, to: macIconSet.appendingPathComponent("icon_\(points)x\(points)@\(scale)x.png"))
    }
}
print("AppIcon → macOS AppIcon and AppIconArt-\(primary)")

if arguments.count == 2 {
    let masters = URL(fileURLWithPath: arguments[1]).appendingPathComponent("02_1024x1024_FullBleed_PNG")
    for (file, name) in setIcons {
        makeAlternate(load(masters.appendingPathComponent("\(file)_1024x1024.png")), name: name)
    }
}
