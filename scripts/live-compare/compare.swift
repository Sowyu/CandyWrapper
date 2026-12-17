// Usage: compare <t3 dir> <ours dir> <out dir> x y w h: ranks the screens both dirs hold by differing pixels in the region and
// writes t3 | ours | diff for each. A pixel differs when a channel is off by more than 48, which skips most font antialiasing.
import AppKit
let a = CommandLine.arguments
let (t3, ours, out) = (a[1], a[2], a[3])
let (x, y, w, h) = (Int(a[4])!, Int(a[5])!, Int(a[6])!, Int(a[7])!)
try! FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func pixels(_ path: String) -> [UInt8]? {
    guard let d = try? Data(contentsOf: URL(filePath: path)), let img = NSBitmapImageRep(data: d)?.cgImage?.cropping(to: CGRect(x: x, y: y, width: w, height: h)) else { return nil }
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    return px
}
var rows: [(Double, String)] = []
for f in try! FileManager.default.contentsOfDirectory(atPath: t3).sorted() where f.hasSuffix(".png") {
    guard let p = pixels(t3 + "/" + f), let q = pixels(ours + "/" + f) else { continue }
    var sheet = [UInt8](repeating: 255, count: w * 3 * h * 4)
    var n = 0
    for r in 0..<h {
        for c in 0..<w {
            let i = (r * w + c) * 4
            let off = max(abs(Int(p[i]) - Int(q[i])), abs(Int(p[i + 1]) - Int(q[i + 1])), abs(Int(p[i + 2]) - Int(q[i + 2])))
            if off > 48 { n += 1 }
            for k in 0..<3 {
                sheet[(r * w * 3 + c) * 4 + k] = p[i + k]
                sheet[(r * w * 3 + w + c) * 4 + k] = q[i + k]
                sheet[(r * w * 3 + 2 * w + c) * 4 + k] = off > 48 ? (k == 0 ? 255 : 40) : p[i + k] / 3
            }
        }
    }
    rows.append((Double(n) / Double(w * h) * 100, f))
    let ctx = CGContext(data: &sheet, width: w * 3, height: h, bitsPerComponent: 8, bytesPerRow: w * 12, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(filePath: out + "/" + f))
}
for (v, f) in rows.sorted(by: { $0.0 > $1.0 }) { print(String(format: "%6.2f%%  %@", v, f)) }
