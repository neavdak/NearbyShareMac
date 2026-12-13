import AppKit
import CoreImage

enum QRCodeGenerator {
    static func generateImage(from string: String, size: CGFloat = 240) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(string.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")

        guard let outputImage = filter.outputImage else { return nil }
        let extent = outputImage.extent.integral
        guard extent.width > 0, extent.height > 0 else { return nil }

        let scale = max(1, floor(size / max(extent.width, extent.height)))
        let scaledSize = CGSize(width: extent.width * scale, height: extent.height * scale)

        let ciContext = CIContext()
        guard let cgImage = ciContext.createCGImage(outputImage, from: extent) else { return nil }

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(scaledSize.width),
            pixelsHigh: Int(scaledSize.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let bitmapRep = rep,
              let ctx = NSGraphicsContext(bitmapImageRep: bitmapRep)?.cgContext else {
            return nil
        }

        ctx.interpolationQuality = .none
        ctx.draw(cgImage, in: CGRect(origin: .zero, size: scaledSize))

        let result = NSImage(size: scaledSize)
        result.addRepresentation(bitmapRep)
        return result
    }
}
