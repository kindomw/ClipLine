import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct RenderIcon {
    static func main() {
        let size = 1024
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
        BrandIcon.draw(in: context, rect: CGRect(x: 0, y: 0, width: size, height: size), colored: true)
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        guard let image = context.makeImage(),
              let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { exit(1) }
        CGImageDestinationAddImage(writer, image, nil)
        if !CGImageDestinationFinalize(writer) { exit(1) }
    }
}
