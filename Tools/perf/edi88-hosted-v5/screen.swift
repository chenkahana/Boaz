import Foundation
import Vision
import ImageIO
import CoreGraphics

guard CommandLine.arguments.count == 3,
      let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[2]) as CFURL, nil),
      let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { exit(2) }
if CommandLine.arguments[1] == "text" {
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .fast
    do {
        try VNImageRequestHandler(cgImage:image).perform([req])
        for row in req.results ?? [] {
            if let line = row.topCandidates(1).first?.string { print(line) }
        }
    } catch { exit(3) }
} else {
    let n=64
    var buf=[UInt8](repeating:0,count:n*n*4)
    let color=CGColorSpaceCreateDeviceRGB()
    buf.withUnsafeMutableBytes { raw in
        guard let c=CGContext(data:raw.baseAddress,width:n,height:n,bitsPerComponent:8,
                              bytesPerRow:n*4,space:color,
                              bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return }
        c.interpolationQuality = .none
        c.draw(image,in:CGRect(x:0,y:0,width:CGFloat(n),height:CGFloat(n)))
    }
    var alpha=0, beta=0
    for y in 20..<44 {
        for x in 18..<46 {
            let i=(y*n+x)*4
            let r=Int(buf[i]),g=Int(buf[i+1]),b=Int(buf[i+2])
            if r>165 && g<105 && b<105 { alpha+=1 }
            if b>155 && r<100 && g<130 { beta+=1 }
        }
    }
    if alpha>380 { print("alpha") }
    else if beta>380 { print("beta") }
    else { print("other") }
}
