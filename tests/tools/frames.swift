import AVFoundation
import AppKit
// frames <movie> [outdir]: for each frame of a recording of the island, its time, width and how much is lit
// (text, artwork, bars). With outdir, also a PNG of every 3rd frame. Used by tests/check.sh.
let url = URL(fileURLWithPath: CommandLine.arguments[1]); let outDir = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil
let asset = AVURLAsset(url: url)
let track = asset.tracks(withMediaType: .video)[0]
let reader = try! AVAssetReader(asset: asset)
let out = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
reader.add(out); reader.startReading()
var i = 0
while let sb = out.copyNextSampleBuffer(), let pb = CMSampleBufferGetImageBuffer(sb) {
    let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
    let p = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
    // island = pure black (<6) columns on a row 20% down; and bright pixel count (text/art) in the island
    let y = h / 5; var first = -1, last = -1; var lit = 0
    for x in 0..<w { let o = y * bpr + x * 4; if p[o] < 6 && p[o+1] < 6 && p[o+2] < 6 { if first < 0 { first = x }; last = x } }
    for yy in 0..<(h*3/4) { for x in stride(from: max(first,0), through: max(last,0), by: 2) { let o = yy*bpr + x*4; if Int(p[o]) + Int(p[o+1]) + Int(p[o+2]) > 200 { lit += 1 } } }
    print(String(format: "%.3f width=%d lit=%d", t, last - first + 1, lit))
    if let outDir, i % 3 == 0 {
        let ci = CIImage(cvPixelBuffer: pb); let rep = NSCIImageRep(ciImage: ci); let img = NSImage(size: rep.size); img.addRepresentation(rep)
        let bm = NSBitmapImageRep(data: img.tiffRepresentation!)!
        try? bm.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(outDir)/fr\(String(format: "%03d", i)).png"))
    }
    CVPixelBufferUnlockBaseAddress(pb, .readOnly); i += 1
}
