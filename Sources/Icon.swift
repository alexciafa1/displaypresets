import AppKit
let out=CommandLine.arguments[1]
let size=1024
let image=NSImage(size:NSSize(width:size,height:size))
image.lockFocus()
let bg=NSBezierPath(roundedRect:NSRect(x:82,y:82,width:860,height:860),xRadius:192,yRadius:192)
NSGradient(colors:[NSColor(calibratedRed:0.23,green:0.56,blue:0.99,alpha:1),NSColor(calibratedRed:0.10,green:0.19,blue:0.49,alpha:1)])!.draw(in:bg,angle:270)
func monitor(_ rect:NSRect, main:Bool) {
    let edge=NSBezierPath(roundedRect:rect,xRadius:38,yRadius:38)
    NSColor(calibratedWhite:1,alpha:main ? 0.96:0.68).setFill(); edge.fill()
    let inset=rect.insetBy(dx:18,dy:18)
    NSColor(calibratedRed:0.10,green:0.23,blue:0.45,alpha:1).setFill()
    NSBezierPath(roundedRect:inset,xRadius:23,yRadius:23).fill()
    if main {
        NSColor.white.setFill()
        NSBezierPath(roundedRect:NSRect(x:inset.minX+16,y:inset.maxY-34,width:inset.width-32,height:13),xRadius:6,yRadius:6).fill()
    }
    NSColor(calibratedWhite:1,alpha:main ? 0.96:0.68).setFill()
    NSBezierPath(roundedRect:NSRect(x:rect.midX-18,y:rect.minY-58,width:36,height:70),xRadius:8,yRadius:8).fill()
    NSBezierPath(roundedRect:NSRect(x:rect.midX-70,y:rect.minY-58,width:140,height:17),xRadius:8,yRadius:8).fill()
}
monitor(NSRect(x:206,y:426,width:440,height:285),main:false)
monitor(NSRect(x:435,y:305,width:390,height:255),main:true)
image.unlockFocus()
let rep=NSBitmapImageRep(data:image.tiffRepresentation!)!
try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:out))
