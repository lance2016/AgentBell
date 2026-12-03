// Renders the approved BreadTerminal app icon, preserving the original mascot artwork.
// Regenerate the release resources with:
//   swift scripts/draw-app-icon.swift && swift scripts/make-icon.swift
// For an exact native-size reference: swift scripts/draw-app-icon.swift 64 /tmp/reference.png
import AppKit

let args = CommandLine.arguments
let root = URL(fileURLWithPath: args[0]).deletingLastPathComponent().deletingLastPathComponent()
let mascot = root.appendingPathComponent("Resources/DesktopMascot/BreadTerminal")
guard let art = NSImage(contentsOf: mascot.appendingPathComponent("body.png")),
      let mandarin = NSImage(contentsOf: mascot.appendingPathComponent("mandarin.png"))
else { fatalError("missing BreadTerminal body.png or mandarin.png") }

let size: Int
let target: String
if args.count == 1 {
    size = 1024
    target = root.appendingPathComponent("Resources/AppIcon-1024.png").path
} else if args.count == 3, let pixels = Int(args[1]), (16...4096).contains(pixels) {
    size = pixels
    target = args[2]
} else {
    fatalError("usage: swift scripts/draw-app-icon.swift [pixels output.png]")
}

func rgb(_ h: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((h>>16)&255)/255, green: CGFloat((h>>8)&255)/255, blue: CGFloat(h&255)/255, alpha: 1)
}
func box(_ x: CGFloat,_ y: CGFloat,_ w: CGFloat,_ h: CGFloat,_ rad: CGFloat,_ color: NSColor) {
    color.setFill(); NSBezierPath(roundedRect: NSRect(x:x,y:y,width:w,height:h),xRadius:rad,yRadius:rad).fill()
}
func bread(_ x:CGFloat,_ y:CGFloat,_ d:CGFloat) {
    // Layer the same screen eyes over the unchanged original mascot body.
    let w=d*0.86, h=w*858/978, left=x+(d-w)/2, bottom=y+d*0.04
    art.draw(in:NSRect(x:left,y:bottom,width:w,height:h),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high])
    // Reuse BreadTerminalView’s live anchor and contact shadow rather than placing a sticker on the curve.
    let f=d*0.22, cx=x+d*0.66
    let contact=bottom+h*(1-0.085)
    NSGraphicsContext.saveGraphicsState()
    let shadow=NSAffineTransform()
    shadow.translateX(by:cx,yBy:contact)
    shadow.scaleX(by:f*0.37,yBy:d*0.021)
    shadow.concat()
    let warm=NSColor(srgbRed:0.30,green:0.13,blue:0.04,alpha:0.32)
    NSGradient(colors:[warm,warm.withAlphaComponent(0.16),warm.withAlphaComponent(0)])!.draw(
        fromCenter:.zero,radius:0.08,toCenter:.zero,radius:1,options:[.drawsBeforeStartingLocation])
    NSGraphicsContext.restoreGraphicsState()
    let fw=f*271/275
    mandarin.draw(in:NSRect(x:cx-fw/2,y:bottom+h*(1-0.09),width:fw,height:f),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:[.interpolation:NSImageInterpolation.high])
    let ew=w*0.082, eh=h*0.180
    for cx in [CGFloat(0.404),0.597] {
        box(left+w*cx-ew/2,bottom+h*0.309,ew,eh,ew/2,rgb(0xA5ECD0))
    }
}
func png(_ w:Int,_ h:Int,_ target:String,draw:()->Void) {
    let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:h,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
    let context=NSGraphicsContext(bitmapImageRep:rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current=context
    context.imageInterpolation = .high
    draw()
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:target))
}
// Exactly the approved composition, drawn on a clear tile rather than the preview's
// surrounding cards. The same 0.87 scale, aspect, offsets and eye geometry are retained.
png(size, size, target) { bread(0, 0, CGFloat(size)) }
print("wrote " + target)
