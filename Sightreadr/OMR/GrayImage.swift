import Accelerate
import CoreGraphics
import Foundation
import ImageIO
import UIKit

/// 8-bit grayscale image buffer used by the OMR staff pipeline.
nonisolated struct GrayImage: Sendable {
    var pixels: [UInt8]
    var width: Int
    var height: Int

    init(pixels: [UInt8], width: Int, height: Int) {
        precondition(width > 0 && height > 0)
        precondition(pixels.count == width * height)
        self.pixels = pixels
        self.width = width
        self.height = height
    }

    init(width: Int, height: Int, fill: UInt8 = 255) {
        precondition(width > 0 && height > 0)
        self.width = width
        self.height = height
        self.pixels = [UInt8](repeating: fill, count: width * height)
    }

    /// Builds a grayscale buffer from a CGImage (already upright).
    static func fromCGImage(_ image: CGImage) -> GrayImage {
        drawGrayscale(image, width: image.width, height: image.height, transform: .identity)
    }

    /// Redraws a UIImage upright (respecting `imageOrientation`) then converts to grayscale.
    /// Safe off the main actor — uses CoreGraphics only (no UIKit rendering).
    static func fromUIImage(_ image: UIImage) -> GrayImage {
        guard let cg = image.cgImage else {
            return GrayImage(width: 1, height: 1, fill: 255)
        }
        return fromCGImage(cg, orientation: image.imageOrientation)
    }

    /// Like EXIF/`UIImage` orientation handling: redraws so pixels are upright.
    static func fromCGImage(_ image: CGImage, orientation: UIImage.Orientation) -> GrayImage {
        let w = image.width
        let h = image.height
        let swap = orientation == .left || orientation == .leftMirrored
            || orientation == .right || orientation == .rightMirrored
        let drawW = swap ? h : w
        let drawH = swap ? w : h

        var transform = CGAffineTransform.identity
        switch orientation {
        case .down, .downMirrored:
            transform = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: CGFloat(w), ty: CGFloat(h))
        case .left, .leftMirrored:
            transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(h), ty: 0)
        case .right, .rightMirrored:
            transform = CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: CGFloat(w))
        default:
            break
        }
        switch orientation {
        case .upMirrored, .downMirrored:
            transform = transform.translatedBy(x: CGFloat(w), y: 0).scaledBy(x: -1, y: 1)
        case .leftMirrored, .rightMirrored:
            transform = transform.translatedBy(x: CGFloat(h), y: 0).scaledBy(x: -1, y: 1)
        default:
            break
        }

        return drawGrayscale(image, width: drawW, height: drawH, transform: transform)
    }

    private static func drawGrayscale(
        _ image: CGImage,
        width: Int,
        height: Int,
        transform: CGAffineTransform
    ) -> GrayImage {
        var pixels = [UInt8](repeating: 255, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else {
                return false
            }
            ctx.interpolationQuality = .high
            ctx.concatenate(transform)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        precondition(ok, "Failed to create grayscale context")
        return GrayImage(pixels: pixels, width: width, height: height)
    }

    /// Downscales so the long side is at most `maxLongSide` (no-op if already smaller).
    func downscaled(maxLongSide: Int = 2400) -> GrayImage {
        let longSide = max(width, height)
        guard longSide > maxLongSide else { return self }
        let scale = Double(maxLongSide) / Double(longSide)
        let nw = max(1, Int((Double(width) * scale).rounded()))
        let nh = max(1, Int((Double(height) * scale).rounded()))
        return resized(width: nw, height: nh)
    }

    /// Box blur via `vImageBoxConvolve_Planar8`. `kernelSize` must be odd (PIL `BoxBlur(r)` ⇒ `2*r+1`).
    func boxBlurred(kernelSize: Int) -> GrayImage {
        var k = max(1, kernelSize)
        if k % 2 == 0 { k += 1 }
        var src = pixels
        var dst = [UInt8](repeating: 255, count: pixels.count)
        let result: vImage_Error = src.withUnsafeMutableBufferPointer { srcBuf in
            dst.withUnsafeMutableBufferPointer { dstBuf in
                var srcImg = vImage_Buffer(
                    data: srcBuf.baseAddress,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: width
                )
                var dstImg = vImage_Buffer(
                    data: dstBuf.baseAddress,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: width
                )
                return vImageBoxConvolve_Planar8(
                    &srcImg,
                    &dstImg,
                    nil,
                    0,
                    0,
                    UInt32(k),
                    UInt32(k),
                    255,
                    vImage_Flags(kvImageEdgeExtend)
                )
            }
        }
        precondition(result == kvImageNoError, "vImageBoxConvolve_Planar8 failed: \(result)")
        return GrayImage(pixels: dst, width: width, height: height)
    }

    /// Rotates by `degrees` (counter-clockwise, matching PIL) with white fill; same canvas size.
    func rotated(degrees: Double) -> GrayImage {
        if degrees == 0 { return self }
        let radians = degrees * .pi / 180
        var src = pixels
        var dst = [UInt8](repeating: 255, count: pixels.count)
        let result: vImage_Error = src.withUnsafeMutableBufferPointer { srcBuf in
            dst.withUnsafeMutableBufferPointer { dstBuf in
                var srcImg = vImage_Buffer(
                    data: srcBuf.baseAddress,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: width
                )
                var dstImg = vImage_Buffer(
                    data: dstBuf.baseAddress,
                    height: vImagePixelCount(height),
                    width: vImagePixelCount(width),
                    rowBytes: width
                )
                return vImageRotate_Planar8(
                    &srcImg,
                    &dstImg,
                    nil,
                    Float(radians),
                    255,
                    vImage_Flags(kvImageBackgroundColorFill)
                )
            }
        }
        if result == kvImageNoError {
            return GrayImage(pixels: dst, width: width, height: height)
        }
        // Fallback: CoreGraphics affine rotate, white fill, same size.
        return rotatedViaCoreGraphics(degrees: degrees)
    }

    func cropped(x: Int, y: Int, width cropW: Int, height cropH: Int) -> GrayImage {
        let x0 = max(0, x)
        let y0 = max(0, y)
        let x1 = min(width, x0 + max(0, cropW))
        let y1 = min(height, y0 + max(0, cropH))
        let nw = max(1, x1 - x0)
        let nh = max(1, y1 - y0)
        var out = [UInt8](repeating: 255, count: nw * nh)
        pixels.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for row in 0..<nh {
                    let srcOff = (y0 + row) * width + x0
                    let dstOff = row * nw
                    for col in 0..<nw {
                        dst[dstOff + col] = src[srcOff + col]
                    }
                }
            }
        }
        return GrayImage(pixels: out, width: nw, height: nh)
    }

    /// Aspect-fit resize into `maxWidth`×`maxHeight` (may be smaller on one side). High-quality CG interpolation.
    func resizedToFit(maxWidth: Int, maxHeight: Int) -> GrayImage {
        guard width > 0, height > 0 else { return self }
        let scale = min(Double(maxWidth) / Double(width), Double(maxHeight) / Double(height))
        let nw = max(1, Int((Double(width) * scale).rounded(.down)))
        let nh = max(1, Int((Double(height) * scale).rounded(.down)))
        return resized(width: nw, height: nh)
    }

    func resized(width newW: Int, height newH: Int) -> GrayImage {
        guard newW > 0, newH > 0 else { return self }
        if newW == width, newH == height { return self }
        guard let cg = makeCGImage() else {
            return GrayImage(width: newW, height: newH, fill: 255)
        }
        var pixels = [UInt8](repeating: 255, count: newW * newH)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: newW,
                height: newH,
                bitsPerComponent: 8,
                bytesPerRow: newW,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: newW, height: newH))
        }
        return GrayImage(pixels: pixels, width: newW, height: newH)
    }

    /// PNG export for debugging.
    func pngData() -> Data? {
        guard let cg = makeCGImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data as CFMutableData,
            "public.png" as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    func makeCGImage() -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    private func rotatedViaCoreGraphics(degrees: Double) -> GrayImage {
        guard let cg = makeCGImage() else { return self }
        var pixels = [UInt8](repeating: 255, count: width * height)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        pixels.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(
                data: raw.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            ctx.setFillColor(gray: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.translateBy(x: CGFloat(width) / 2, y: CGFloat(height) / 2)
            ctx.rotate(by: CGFloat(degrees * .pi / 180))
            ctx.translateBy(x: -CGFloat(width) / 2, y: -CGFloat(height) / 2)
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return GrayImage(pixels: pixels, width: width, height: height)
    }
}
