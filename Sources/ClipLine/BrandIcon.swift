import AppKit

enum StatusChannel: String, CaseIterable {
    case line, notes

    var title: String { self == .line ? L("Clothesline") : L("Clipboard history") }


}

enum BrandIcon {
    static func draw(in context: CGContext, rect: CGRect, colored: Bool) {
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / 24, y: rect.height / 24)

        // 1. macOS 风格圆角矩形底座（仅彩色主图标绘制）
        if colored {
            let baseRect = CGRect(x: 1.5, y: 1.5, width: 21, height: 21)
            let basePath = CGPath(roundedRect: baseRect, cornerWidth: 4.8, cornerHeight: 4.8, transform: nil)
            context.saveGState()
            context.addPath(basePath)
            context.clip()
            let bgColors = [
                NSColor(srgbRed: 0.20, green: 0.20, blue: 0.22, alpha: 1).cgColor,
                NSColor(srgbRed: 0.11, green: 0.11, blue: 0.13, alpha: 1).cgColor
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                         colors: bgColors, locations: [0, 1]) {
                context.drawLinearGradient(gradient, start: CGPoint(x: 12, y: 22.5), end: CGPoint(x: 12, y: 1.5), options: [])
            }
            context.restoreGState()

            context.setStrokeColor(NSColor(white: 1, alpha: 0.14).cgColor)
            context.setLineWidth(0.45)
            context.addPath(basePath)
            context.strokePath()
        }

        // 2. 像素金色问号盲盒主体 (13x13 居中于 24x24 画布)
        let box = CGRect(x: 5.5, y: 5.5, width: 13.0, height: 13.0)
        let px: CGFloat = 1.0

        if colored {
            context.setFillColor(NSColor(white: 0, alpha: 0.45).cgColor)
            context.fill(CGRect(x: box.minX + 0.5, y: box.minY - 0.7, width: box.width - 1.0, height: 1.2))

            context.setFillColor(NSColor(srgbRed: 0.98, green: 0.80, blue: 0.08, alpha: 1).cgColor)
            context.fill(box)

            context.setFillColor(NSColor(srgbRed: 0.99, green: 0.88, blue: 0.28, alpha: 1).cgColor)
            context.fill(CGRect(x: box.minX, y: box.maxY - px, width: box.width, height: px))
            context.fill(CGRect(x: box.minX, y: box.minY, width: px, height: box.height))

            context.setFillColor(NSColor(srgbRed: 0.79, green: 0.54, blue: 0.02, alpha: 1).cgColor)
            context.fill(CGRect(x: box.minX, y: box.minY, width: box.width, height: px))
            context.fill(CGRect(x: box.maxX - px, y: box.minY, width: px, height: box.height))

            context.setStrokeColor(NSColor(srgbRed: 0.16, green: 0.15, blue: 0.14, alpha: 1).cgColor)
            context.setLineWidth(0.55)
            context.stroke(box)

            let rivetColor = NSColor(srgbRed: 0.45, green: 0.28, blue: 0.02, alpha: 1).cgColor
            context.setFillColor(rivetColor)
            let rivets = [
                CGPoint(x: box.minX + 1.4, y: box.maxY - 2.2),
                CGPoint(x: box.maxX - 2.2, y: box.maxY - 2.2),
                CGPoint(x: box.minX + 1.4, y: box.minY + 1.4),
                CGPoint(x: box.maxX - 2.2, y: box.minY + 1.4)
            ]
            for pt in rivets {
                context.fill(CGRect(x: pt.x, y: pt.y, width: 0.8, height: 0.8))
            }
        } else {
            context.setStrokeColor(NSColor.black.cgColor)
            context.setLineWidth(1.1)
            context.stroke(box.insetBy(dx: 0.5, dy: 0.5))
        }

        // 3. 像素阶梯问号 "?"
        let questionRows: [(row: Int, cols: ClosedRange<Int>)] = [
            (0, 1...5),
            (1, 0...1), (1, 5...6),
            (2, 5...6),
            (3, 3...5),
            (4, 2...4),
            (5, 2...4),
            (7, 2...4),
            (8, 2...4)
        ]

        let qStartX = box.minX + 3.0
        let qTopY = box.maxY - 2.0

        func fillQuestion(offsetX: CGFloat, offsetY: CGFloat, color: CGColor) {
            context.setFillColor(color)
            for item in questionRows {
                let y = qTopY - CGFloat(item.row + 1) * px + offsetY
                for col in item.cols {
                    let x = qStartX + CGFloat(col) * px + offsetX
                    context.fill(CGRect(x: x, y: y, width: px + 0.04, height: px + 0.04))
                }
            }
        }

        if colored {
            fillQuestion(offsetX: 0.75, offsetY: -0.75,
                         color: NSColor(srgbRed: 0.16, green: 0.15, blue: 0.14, alpha: 1).cgColor)
            fillQuestion(offsetX: 0, offsetY: 0,
                         color: NSColor(srgbRed: 0.98, green: 0.98, blue: 0.98, alpha: 1).cgColor)
        } else {
            fillQuestion(offsetX: 0, offsetY: 0, color: NSColor.black.cgColor)
        }
    }
}
