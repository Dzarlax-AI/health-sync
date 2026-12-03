import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("docs/app-store/creative")
let appRoot = base.deletingLastPathComponent()
let sleep = NSImage(contentsOf: appRoot.appendingPathComponent("screenshots/en/light/store-en-light-02-sleep.png"))!
let trends = NSImage(contentsOf: appRoot.appendingPathComponent("screenshots/en/dark/store-en-dark-04-trends.png"))!

func phone(_ image: NSImage, x: CGFloat, y: CGFloat, width: CGFloat) {
    let h = width * 2622 / 1206
    let rect = NSRect(x:x, y:y, width:width, height:h)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow(); shadow.shadowBlurRadius=55; shadow.shadowOffset=NSSize(width:0,height:22); shadow.shadowColor=NSColor.black.withAlphaComponent(0.16); shadow.set()
    NSColor(calibratedRed:0.14,green:0.15,blue:0.19,alpha:1).setFill()
    NSBezierPath(roundedRect:rect.insetBy(dx:-9,dy:-9),xRadius:76,yRadius:76).fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.saveGraphicsState()
    NSBezierPath(roundedRect:rect,xRadius:68,yRadius:68).addClip()
    image.draw(in:rect,from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
    NSGraphicsContext.restoreGraphicsState()
}
func scene(_ locale: String) {
    let full=NSRect(x:0,y:0,width:3840,height:1646)
    NSColor(calibratedRed:0.988,green:0.980,blue:0.969,alpha:1).setFill(); full.fill()
    NSGradient(starting:NSColor(calibratedRed:0.99,green:0.98,blue:0.97,alpha:1),ending:NSColor(calibratedRed:0.92,green:0.89,blue:0.96,alpha:1))!.draw(in:full,angle:0)
    let font=NSFont.systemFont(ofSize:144,weight:.semibold)
    let attrs: [NSAttributedString.Key:Any]=[.font:font,.foregroundColor:NSColor(calibratedRed:0.14,green:0.15,blue:0.19,alpha:1),.kern:-5]
    let lines = locale == "ru" ? ["Ваше здоровье.","Ваш сервер."] : ["Your health.","Your server."]
    for (i,line) in lines.enumerated() {
        let text=NSAttributedString(string:line,attributes:attrs)
        precondition(text.size().width < 1250, "Headline exceeded safe text width")
        text.draw(at:NSPoint(x:860,y:560+CGFloat(i)*164))
    }
    phone(trends,x:2810,y:420,width:420)
    phone(sleep,x:2230,y:210,width:550)
}
func export(_ name: String, width: Int, height: Int, draw: ()->Void) {
    let cg = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
    cg.translateBy(x:0,y:CGFloat(height)); cg.scaleBy(x:1,y:-1)
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current=NSGraphicsContext(cgContext:cg,flipped:true)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    let image = cg.makeImage()!
    let destination = CGImageDestinationCreateWithURL(base.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString,1,nil)!
    CGImageDestinationAddImage(destination,image,nil)
    precondition(CGImageDestinationFinalize(destination))
}
for locale in ["en-US","ru"] {
    export("header-v2-universal-\(locale).png",width:5244,height:2950) {
        NSColor(calibratedRed:0.988,green:0.980,blue:0.969,alpha:1).setFill(); NSRect(x:0,y:0,width:5244,height:2950).fill()
        let cg=NSGraphicsContext.current!.cgContext
        cg.translateBy(x:0,y:352); cg.scaleBy(x:1.365625,y:1.365625)
        scene(locale)
    }
    export("header-v2-mobile-\(locale).png",width:590,height:350) {
        let scale:CGFloat=350/1646
        let cg=NSGraphicsContext.current!.cgContext
        cg.translateBy(x:(590-3840*scale)/2,y:0); cg.scaleBy(x:scale,y:scale)
        scene(locale)
    }
}
print("Rendered two opaque universal PNGs and two 590x350 mobile crop previews. Headline widths fit the central safe area.")
