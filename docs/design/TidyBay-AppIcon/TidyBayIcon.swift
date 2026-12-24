import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers


// Run inside the unpacked TidyBay-AppIcon directory to redraw AppIcon.png and AppIcon.icon.
// The static PNG owns its keyline. Icon Composer owns the mask in layered mode.
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let bounds = CGRect(x: 0, y: 0, width: 1024, height: 1024)
func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
func ink(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    let values = [16,8,0].map { CGFloat((hex >> $0) & 255) / 255 } + [alpha]
    return CGColor(colorSpace: rgb, components: values)!
}

func shape(_ x: CGFloat, _ y: CGFloat, _ segments: [[CGFloat]], close: Bool = true) -> CGPath {
    let p = CGMutablePath()
    p.move(to: point(x, y))
    for v in segments {
        switch v.count {
        case 2: p.addLine(to: point(v[0],v[1]))
        case 4: p.addQuadCurve(to: point(v[2],v[3]), control: point(v[0],v[1]))
        default: p.addCurve(to: point(v[4],v[5]), control1: point(v[0],v[1]), control2: point(v[2],v[3]))
        }
    }
    if close { p.closeSubpath() }
    return p
}

let plate = shape(390,100,[[634,100],[740,100,793,100,849,138],[865,149,875,159,886,175],
        [924,231,924,284,924,390],[924,634],[924,740,924,793,886,849],[875,865,865,875,849,886],
        [793,924,740,924,634,924],[390,924],[284,924,231,924,175,886],[159,875,149,865,138,849],
        [100,793,100,740,100,634],[100,390],[100,284,100,231,138,175],[149,159,159,149,175,138],[231,100,284,100,390,100]])
func bitmap(_ width: Int) -> CGContext {
    let c = CGContext(data:nil,width:width,height:width,bitsPerComponent:8,bytesPerRow:0,space:rgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setAllowsAntialiasing(true); c.setShouldAntialias(true)
    return c
}

let mist = (0x163c80,0x105094)
let sunrise: CGImage = {
    let url = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
        .appendingPathComponent("Bay.svg")
    // The SVG is a complete composition. Remove its boat only for the background
    // pass, since the same paths are painted at the target size on separate layers.
    guard var svg = try? String(contentsOf:url,encoding:.utf8),
          let start = svg.range(of:"<!-- foreground:start -->"),
          let end = svg.range(of:"<!-- foreground:end -->"),
          start.upperBound <= end.lowerBound else { fatalError("找不到帆船图层") }
    svg.removeSubrange(start.lowerBound..<end.upperBound)
    guard let scene = NSImage(data:Data(svg.utf8)),
          let pixels = scene.cgImage(forProposedRect:nil,context:nil,hints:nil)
    else { fatalError("无法读取 Bay.svg") }
    return pixels
}()

func paintBay(_ c: CGContext, masked: Bool) {
    c.saveGState()
    defer { c.restoreGState() }
    if masked { c.addPath(plate); c.clip() }
    c.translateBy(x:100,y:924)
    c.scaleBy(x:1,y:-1)
    c.interpolationQuality = .high
    c.draw(sunrise,in:CGRect(x:0,y:0,width:824,height:824))
}



// Boat paths use the local coordinates of docs/readme/bay.svg, translate(989 327).
enum Layer: String, CaseIterable {
    case bay, rig, sails
    var title: String {
        switch self {
        case .bay: return "日出海湾与倒影"
        case .rig: return "桅杆与船身"
        case .sails: return "双帆与橙旗"
        }
    }
}

func boat(_ c: CGContext, layer: Layer, size: Int) {
    let small = size <= 64
    let tiny = size <= 32
    c.saveGState()
    defer { c.restoreGState() }
    let scale: CGFloat = tiny ? 4.95 : 4.48
    c.translateBy(x:512,y:tiny ? 746 : 701)
    c.scaleBy(x:scale,y:scale)
    func fill(_ path: CGPath, _ color: Int, alpha: CGFloat = 1) {
        c.addPath(path)
        c.setFillColor(ink(color,alpha))
        c.fillPath()
    }
    switch layer {
    case .bay:
        if small { return }
        c.setStrokeColor(ink(0xe6fcff,0.91))
        c.setLineWidth(1.1)
        c.setLineCap(.round)
        // Keep the wake inside the icon safe area.
        for (x,y,end) in [(-73,4,70),(-61,9,-24),(21,10,47)] {
            c.move(to:point(CGFloat(x),CGFloat(y)))
            c.addLine(to:point(CGFloat(end),CGFloat(y)))
        }
        c.strokePath()
        fill(shape(-29,10,[[17,10],[-4,14],[21,21],[-3,21],[4,32],[-29,26],[-12,21],[-32,18],[-21,15]]),0xe7f8ff,alpha:0.35)
    case .rig:
        c.setStrokeColor(ink(0x1c416c))
        c.setLineWidth(tiny ? 6 : (small ? 4 : 2.5))
        c.move(to:point(3,-104))
        c.addLine(to:point(3,-5))
        c.strokePath()
        fill(shape(-65,-11,[[64,-11],[42,tiny ? 7 : 3],[-49,tiny ? 7 : 3]]),0x102e56)
        if !tiny {
            fill(shape(-65,-11,[[64,-11],[57,-6],[-60,-6]]),0xfef8e8)
        }
    case .sails:
        fill(shape(5,-103,[[tiny ? 34 : 28,-96],[5,tiny ? -86 : -90]]),0xff9b59)
        fill(shape(-1,-97,[[-42,-54,-54,-18],[-1,-20]]),0xfffef2)
        c.saveGState()
        c.addPath(shape(-54,-18,[[-1,-20],[-1,-58]]))
        c.clip()
        // SVG gradient uses objectBoundingBox coordinates.
        c.translateBy(x:-54,y:-58)
        c.scaleBy(x:53,y:40)
        let g=CGGradient(colorsSpace:rgb,colors:[ink(0xecffff),ink(0x93e4ff)] as CFArray,locations:[0,1])!
        c.drawLinearGradient(g,start:.zero,end:point(1,0.8),options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        c.restoreGState()
        fill(shape(8,-85,[[53,-18],[8,-18]]),0xfff1cc)
        fill(shape(8,-85,[[53,-18],[27,-37]]),0xffb36c)
    }
}

func image(_ layers: [Layer], native: Bool, size: Int = 1024) -> Data {
    let width = size >= 512 ? 3072 : 1024
    let k = CGFloat(width)/1024
    let c=bitmap(width)
    c.translateBy(x:0,y:CGFloat(width))
    c.scaleBy(x:k,y:-k)
    if native {
        c.translateBy(x:512,y:512)
        c.scaleBy(x:1024.0/824.0,y:1024.0/824.0)
        c.translateBy(x:-512,y:-512)
    } else {
        c.saveGState()
        c.setShadow(offset:CGSize(width:0,height:-8*k),blur:15*k,color:ink(0x001732,0.17))
        c.addPath(plate)
        c.setFillColor(ink(mist.1))
        c.fillPath()
        c.restoreGState()
    }
    for layer in layers {
        if layer == .bay { paintBay(c,masked:!native) }
        boat(c,layer:layer,size:size)
    }
    let reduced=bitmap(size)
    reduced.interpolationQuality = .high
    reduced.draw(c.makeImage()!,in:CGRect(x:0,y:0,width:size,height:size))
    let bytes=NSMutableData()
    let dest=CGImageDestinationCreateWithData(bytes,UTType.png.identifier as CFString,1,nil)!
    CGImageDestinationAddImage(dest,reduced.makeImage()!,nil)
    precondition(CGImageDestinationFinalize(dest))
    return bytes as Data
}

func colorSpec(_ value:Int) -> String {
    let channels=[16,8,0].map { String(format:"%.5f",Double((value >> $0) & 255)/255.0) }
    return "srgb:" + channels.joined(separator:",") + ",1.00000"
}

let folder = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
let layers = Layer.allCases
let master = image(layers,native:false)
try master.write(to:folder.appendingPathComponent("AppIcon.png"),options:.atomic)
if !CommandLine.arguments.contains("--master") {
    let package = folder.appendingPathComponent("AppIcon.icon")
    let assets = package.appendingPathComponent("Assets")
    let sizes = folder.appendingPathComponent("AppIcon.iconset")
    for directory in [assets,sizes] {
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
    }
    var groups = [[String:Any]]()
    for layer in layers.reversed() {
        let filename = layer.rawValue + ".png"
        try image([layer],native:true).write(to:assets.appendingPathComponent(filename),options:.atomic)
        let glass = layer == .sails
        let record: [String:Any] = ["image-name":filename,"name":layer.title,"glass":glass]
        let shadow: [String:Any] = ["kind":"neutral","opacity":glass ? 0.10 : 0.0]
        let material: [String:Any] = ["enabled":glass,"value":glass ? 0.10 : 0.0]
        groups.append(["layers":[record],"shadow":shadow,"translucency":material])
    }
    let spec: [String:Any] = [
        "fill":["linear-gradient":[colorSpec(mist.0),colorSpec(mist.1)]],
        "groups":groups,"supported-platforms":["squares":"shared"]
    ]
    try JSONSerialization.data(withJSONObject:spec,options:[.prettyPrinted,.sortedKeys])
        .write(to:package.appendingPathComponent("icon.json"),options:.atomic)
    var cache = [1024:master]
    for side in [16,32,128,256,512] {
        for multiplier in 1...2 {
            let size = side * multiplier
            let suffix = multiplier == 2 ? "@2x" : ""
            let file = sizes.appendingPathComponent("icon_\(side)x\(side)\(suffix).png")
            let bytes = cache[size] ?? image(layers,native:false,size:size)
            cache[size] = bytes
            try bytes.write(to:file,options:.atomic)
        }
    }
}
