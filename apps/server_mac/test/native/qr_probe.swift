import Cocoa
import CoreImage

@main struct QRProbe {
  static func main() throws {
    let text = "eno-verification:non-redeemable-fixture-" + String(repeating: "X", count: 250)
    guard let png = EnoQRCode.png(for: text),
          let bitmap = NSBitmapImageRep(data: png) else { fatalError("QR generation failed") }
    precondition(bitmap.pixelsWide >= 1024 && bitmap.pixelsWide == bitmap.pixelsHigh, "Retina square QR required")
    var colors = Set<Int>()
    for y in 0..<bitmap.pixelsHigh {
      for x in 0..<bitmap.pixelsWide {
        let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.genericGray)!
        colors.insert(Int((color.whiteComponent * 255).rounded()))
      }
    }
    precondition(colors == Set([0,255]), "No interpolated QR pixels")
    for x in 0..<bitmap.pixelsWide {
      precondition(bitmap.colorAt(x:x,y:0)!.usingColorSpace(.genericGray)!.whiteComponent > 0.99, "White quiet zone")
    }
    let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])!
    let decoded = detector.features(in: CIImage(data:png)!).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    precondition(decoded == [text], "Native PNG must decode to exact input")
    if CommandLine.arguments.count > 1 { try png.write(to: URL(fileURLWithPath:CommandLine.arguments[1])) }
    print("Native QR: square Retina PNG, binary pixels, quiet zone, exact decode PASS")
  }
}
