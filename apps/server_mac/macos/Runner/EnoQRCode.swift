import Cocoa
import CoreImage

/// A binary, integer-scaled QR raster with at least four white modules per edge.
enum EnoQRCode {
  static func png(for text: String, minimumPixels: Int = 1024) -> Data? {
    guard !text.isEmpty, text.utf8.count <= 2048,
          let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    filter.setValue(Data(text.utf8), forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let image = filter.outputImage,
          let modules = CIContext().createCGImage(image, from: image.extent.integral) else { return nil }
    let quiet = 4
    let width = modules.width + quiet * 2
    let scale = max(1, Int(ceil(Double(min(4096, max(1, minimumPixels))) / Double(width))))
    let pixels = width * scale
    guard let context = CGContext(data: nil, width: pixels, height: pixels,
          bitsPerComponent: 8, bytesPerRow: pixels, space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
    context.interpolationQuality = .none
    context.draw(modules, in: CGRect(x: quiet * scale, y: quiet * scale,
                 width: modules.width * scale, height: modules.height * scale))
    guard let raster = context.makeImage() else { return nil }
    return NSBitmapImageRep(cgImage: raster).representation(using: .png, properties: [:])
  }
}
