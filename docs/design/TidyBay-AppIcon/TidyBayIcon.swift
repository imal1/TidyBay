import Foundation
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

typealias P = CGPoint
struct Layer {
    let file: String
    let title: String
    let path: CGPath
    let colors: (Int,Int)
    var facet: CGPath? = nil
    var facetColors: (Int,Int) = (0x128ec8,0x66ece4)
}
let white = (0xffffff,0xd8faff)
let sea = (0x49e6e2,0xb5fff7)
let glimmer = (0xffffff,0xf4ffff)
let blue = (0x0985bb,0x0865b7)

func star(_ x: CGFloat,_ y: CGFloat,_ radius: CGFloat) -> CGPath {
    let s = CGMutablePath()
    s.move(to:point(0,-1))
    for i in 0..<4 {
        let t = CGAffineTransform(rotationAngle:CGFloat(i) * .pi / 2)
        s.addCurve(to:point(0.93,-0.075).applying(t),
                   control1:point(0.12,-1).applying(t),
                   control2:point(0.055,-0.245).applying(t))
        s.addQuadCurve(to:point(1,0).applying(t),control:point(1,-0.06).applying(t))
    }
    s.closeSubpath()
    var matrix = CGAffineTransform(translationX:x,y:y).scaledBy(x:radius,y:radius)
    return s.copy(using:&matrix)!
}


// B. Reuse the original bay geometry without the foreground or the system mask.
let mist = (0x75a6db,0x5a85be)
let backdrop = Layer(file:"bay",title:"晴蓝海湾",path:plate,colors:mist)
func paintBay(_ c: CGContext, masked: Bool) {
    c.saveGState()
    defer { c.restoreGState() }
    if masked { c.addPath(plate); c.clip() }
    func wash(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ color:Int,_ alpha:CGFloat) {
        c.saveGState()
        c.translateBy(x:x,y:y)
        c.scaleBy(x:w,y:h)
        let g=CGGradient(colorsSpace:rgb,colors:[ink(color,alpha),ink(color,0)] as CFArray,locations:[0,1])!
        c.drawRadialGradient(g,startCenter:.zero,startRadius:0,endCenter:.zero,endRadius:1,options:[])
        c.restoreGState()
    }
    let base=CGGradient(colorsSpace:rgb,colors:[ink(mist.0),ink(0x5184c7),ink(0x4875bc),ink(mist.1)] as CFArray,locations:[0,0.36,0.74,1])!
    c.drawLinearGradient(base,start:point(323,84),end:point(672,927),options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
    wash(207,122,646,494,0xafd3f6,0.64)
    wash(902,267,473,540,0x8eb4ef,0.46)
    wash(228,812,494,311,0x6aa0e6,0.52)
    wash(962,888,432,393,0x88baea,0.60)
    let swell=shape(51,597,[[259,563,367,785,613,793],[764,798,873,742,973,622],[979,995],[44,995]])
    let tide=shape(50,749,[[275,903,436,891,667,773],[805,703,886,703,969,725],[977,962],[41,962]])
    c.saveGState()
    c.addPath(swell); c.clip()
    c.setAlpha(0.45)
    paint(c,swell,(0x9fc6f1,0x5482c7))
    c.setAlpha(1)
    wash(93,600,294,251,0xbfdcf7,0.40)
    c.restoreGState()
    c.saveGState()
    c.addPath(tide); c.clip()
    c.setAlpha(0.35)
    paint(c,tide,(0xbcd9f7,0x6d97d4))
    c.setAlpha(1)
    wash(930,697,301,163,0xc3ddf8,0.33)
    c.restoreGState()
    if masked {
        c.setStrokeColor(ink(0xeef4ff,0.19)); c.setLineWidth(4)
        c.addPath(plate); c.strokePath()
    }
}
let origami: [Layer] = [
    Layer(file:"fold",title:"丝带折面",path:shape(420,378,[
        [586,378],[586,647],[586,666,572,680],
        [450,792],[420,819,420,778]
    ]),colors:(0xcce7ff,0xf5fbff),facet:shape(409,402,[[610,402],[610,607]]),
        facetColors:(0x87b8f1,0xc2e0ff)),
    Layer(file:"bar",title:"折纸横笔",path:shape(239,399,[
        [332,296],[346,280,371,280],[766,280],
        [799,280,777,306],[683,411],[667,429,645,429],
        [254,429],[214,429,239,399]
    ]),colors:(0xffffff,0xedf3ff)),
    Layer(file:"glint",title:"星芒",path:star(711,552,68),colors:(0xffffff,0xf1f6ff))
]


func paint(_ c: CGContext,_ path: CGPath,_ colors:(Int,Int)) {
    c.saveGState()
    let box=path.boundingBoxOfPath
    c.addPath(path)
    c.clip(using:.evenOdd)
    let colorsArray=[ink(colors.0),ink(colors.1)] as CFArray
    let g=CGGradient(colorsSpace:rgb,colors:colorsArray,locations:[0,1])!
    c.drawLinearGradient(g,start:point(box.midX,box.minY),end:point(box.midX,box.maxY),options:[])
    c.restoreGState()
}

func image(_ layers: [Layer], native: Bool) -> Data {
    let c=bitmap(3072)
    c.translateBy(x:0,y:3072)
    c.scaleBy(x:3,y:-3)
    if native {
        c.translateBy(x:512,y:512)
        c.scaleBy(x:1024.0/824.0,y:1024.0/824.0)
        c.translateBy(x:-512,y:-512)
    } else {
        c.saveGState()
        c.setShadow(offset:CGSize(width:0,height:-24),blur:46,color:ink(0x001732,0.17))
        c.addPath(plate)
        c.setFillColor(ink(layers.first?.file == backdrop.file ? mist.1 : blue.1))
        c.fillPath()
        c.restoreGState()
        if layers.first?.file != backdrop.file { paint(c,plate,blue) }
    }
    for layer in layers {
        if layer.file == backdrop.file {
            paintBay(c,masked:!native)
            continue
        }
        paint(c,layer.path,layer.colors)
        if let fold=layer.facet {
            c.saveGState()
            c.addPath(layer.path)
            c.clip()
            paint(c,fold,layer.facetColors)
            c.restoreGState()
        }
    }
    let reduced=bitmap(1024)
    reduced.interpolationQuality = .high
    reduced.draw(c.makeImage()!,in:bounds)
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
func glass(_ layers:[Layer],depth:Double) -> [String:Any] {
    let records:[[String:Any]]=layers.map { ["image-name":$0.file+".png","name":$0.title,"glass":true] }
    return ["layers":records,"shadow":["kind":"neutral","opacity":0.10] as [String:Any],
            "translucency":["enabled":true,"value":depth] as [String:Any]]
}

let folder = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
let name = "AppIcon"
let layers = origami
do {
    let package=folder.appendingPathComponent(name+".icon")
    let assets=package.appendingPathComponent("Assets")
    try FileManager.default.createDirectory(at:assets,withIntermediateDirectories:true)
    let isOrigami = true
    let artwork = isOrigami ? [backdrop] + layers : layers
    let ground = isOrigami ? mist : blue
    for layer in artwork {
        try image([layer],native:true).write(to:assets.appendingPathComponent(layer.file+".png"),options:.atomic)
    }
    var groups = [glass([layers[0]],depth:0.16),glass(Array(layers.dropFirst()),depth:0.12)]
    if isOrigami {
        let backgroundLayer: [String:Any] = ["image-name":"bay.png","name":backdrop.title,"glass":false]
        groups.insert(["layers":[backgroundLayer],"shadow":["kind":"neutral","opacity":0.0] as [String:Any],
                       "translucency":["enabled":false,"value":0.0] as [String:Any]],at:0)
    }
    let spec:[String:Any]=[
        "fill":["linear-gradient":[colorSpec(ground.0),colorSpec(ground.1)]],
        // Icon Composer lists the frontmost group first, unlike Core Graphics drawing order.
        "groups":Array(groups.reversed()),
        "supported-platforms":["squares":"shared"]
    ]
    try JSONSerialization.data(withJSONObject:spec,options:[.prettyPrinted,.sortedKeys])
        .write(to:package.appendingPathComponent("icon.json"),options:.atomic)
    try image(artwork,native:false).write(to:folder.appendingPathComponent(name+".png"),options:.atomic)
}
